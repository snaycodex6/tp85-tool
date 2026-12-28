using System.Text.Json;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;
using Zeroconf;

namespace TP85;

internal static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        bool check = args is ["--check-window"];
        if (args is ["--check-transfers"])
        {
            try
            {
                Updates.CheckPackage();
                Console.Error.WriteLine("Version et clé vérifiées.");
                var test = Task.Run(UsbTransport.CheckTransfers);
                test.WaitAsync(TimeSpan.FromSeconds(15)).GetAwaiter().GetResult();
                return 0;
            }
            catch (Exception error)
            {
                Console.Error.WriteLine(error);
                return 2;
            }
        }
        var service = new Service(check ? () => [] : Usb.Devices, device => new UsbTransport(device), Discover);
        if (args is ["--request"]) return service.Command();
        ApplicationConfiguration.Initialize();
        using var window = new MainWindow(service, check);
        Application.Run(window);
        return window.ExitCode;
    }

    private static object Discover()
    {
        // Only query advertised printer services. No host or port scan.
        const string serviceType = "_pdl-datastream._tcp.local.";
        try
        {
            using var timeout = new CancellationTokenSource(5000);
            var results = ZeroconfResolver.ResolveAsync(serviceType, TimeSpan.FromSeconds(3), retries: 1,
                cancellationToken: timeout.Token).GetAwaiter().GetResult();
            var printers = (from host in results
                            from entry in host.Services.Values
                            where entry.Name.Equals(serviceType, StringComparison.OrdinalIgnoreCase)
                                  && entry.Port is > 0 and <= 65535
                            from ip in host.IPAddresses
                            where Settings.IPv4(ip)
                            select new { name = host.DisplayName, ip, port = entry.Port })
                .DistinctBy(d => (d.ip, d.port)).ToArray();
            return new { devices = printers, found = printers.Select(p => p.ip).ToArray() };
        }
        catch (Exception)
        {
            throw new Issue("Recherche Bonjour indisponible. Autorisez le réseau local ou entrez l’adresse IP.", "network");
        }
    }
}

internal sealed class MainWindow : Form
{
    private const string Origin = "https://tp85.invalid/";
    private const string Page = Origin + "tp85ui.html";
    private readonly WebView2 view = new() { Dock = DockStyle.Fill };
    private readonly SemaphoreSlim queue = new(1, 1);
    private readonly Service service;
    private readonly bool check;
    private readonly WindowState state = new();
    private bool writing, sharing;
    private readonly CancellationTokenSource updates = new();
    private bool Unavailable => state.Failed || IsDisposed || Disposing;
    private LocalDocument? currentDocument;
    public int ExitCode { get; private set; }

    public MainWindow(Service service, bool check)
    {
        this.service = service;
        this.check = check;
        ExitCode = check ? 2 : 0;
        Text = "TP85 Tool";
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        StartPosition = FormStartPosition.CenterScreen;
        AutoScaleMode = AutoScaleMode.Dpi;
        Load += (_, _) =>
        {
            // The handle now has its monitor DPI and WinForms has completed initial scaling.
            var layout = TP85.WindowState.Fit(Screen.FromControl(this).WorkingArea,
                SizeFromClientSize(LogicalToDeviceUnits(new Size(990, 670))),
                SizeFromClientSize(LogicalToDeviceUnits(new Size(790, 555))));
            MinimumSize = layout.Minimum;
            Bounds = layout.Bounds;
        };
        Controls.Add(view);
        Shown += Start;
        FormClosed += (_, _) => { lock (Updates.InstallGate) updates.Cancel(); };
        FormClosing += (_, e) =>
        {
            e.Cancel = !state.AllowClose(writing || sharing, () =>
                MessageBox.Show(this, "Les réglages sont encore en cours de vérification. Quitter quand même ?",
                    "Enregistrement en cours", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2)
                    == DialogResult.Yes);
            if (!e.Cancel) currentDocument = null;
        };
    }

    private async Task MonitorUpdates(CoreWebView2 web, CancellationToken token)
    {
        bool installed = false;
        while (!token.IsCancellationRequested)
        {
            try
            {
                if (!installed) installed = await Task.Run(() => Updates.InstallAsync(token), token);
                if (token.IsCancellationRequested) return;
                if (installed)
                {
                    Text = "TP85 Tool · Mise à jour installée, redémarrage en attente";
                    if (!writing && !sharing && !state.SharePending && queue.CurrentCount == 1 &&
                        await web.ExecuteScriptAsync("prepareUpdateRestart()") == "true" && !token.IsCancellationRequested)
                    {
                        try
                        {
                            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(Environment.ProcessPath!)
                                { UseShellExecute = false });
                            Close();
                            return;
                        }
                        catch { await web.ExecuteScriptAsync("document.body.inert=false;state.busy=false"); }
                    }
                }
            }
            catch (Exception) when (!token.IsCancellationRequested)
            {
                if (!installed) Text = "TP85 Tool · Mise à jour indisponible, nouvel essai dans une heure";
            }
            catch (Exception) { return; }
            await Task.Delay(installed ? TimeSpan.FromSeconds(10) : TimeSpan.FromHours(1), token);
            if (!installed && !token.IsCancellationRequested) Text = "TP85 Tool";
        }
    }

    private void Fail(string message)
    {
        if (Unavailable) return;
        currentDocument = null;
        sharing = writing = false;
        ExitCode = 2;
        if (state.Fail(message, check ? Console.Error : null,
            reason => MessageBox.Show(this, reason, Text, MessageBoxButtons.OK, MessageBoxIcon.Error)))
            Close();
    }

    private async void Start(object? sender, EventArgs e)
    {
        try
        {
            var profile = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TP85Tool", "WebView2");
            var env = await CoreWebView2Environment.CreateAsync(userDataFolder: profile);
            if (IsDisposed) return;
            var options = env.CreateCoreWebView2ControllerOptions();
            options.IsInPrivateModeEnabled = true;
            await view.EnsureCoreWebView2Async(env, options);
            if (IsDisposed) return;
            view.AllowExternalDrop = false;
            var web = view.CoreWebView2;
            web.Settings.AreHostObjectsAllowed = false;
            web.Settings.AreDevToolsEnabled = false;
            web.Settings.AreDefaultContextMenusEnabled = false;
            web.Settings.AreBrowserAcceleratorKeysEnabled = false;
            web.Settings.IsPasswordAutosaveEnabled = false;
            web.Settings.IsGeneralAutofillEnabled = false;
            web.Settings.IsStatusBarEnabled = false;
            web.Settings.IsZoomControlEnabled = false;
            web.NewWindowRequested += (_, args) => args.Handled = true;
            web.NavigationStarting += (_, args) =>
            {
                args.Cancel = Unavailable || args.Uri != Page;
                if (!args.Cancel)
                    currentDocument = new LocalDocument(args.NavigationId, check, () => new ComputerWifi(
                        WindowsWifi.Current, WindowsWifi.ReadKey, Usb.Devices, device => new UsbTransport(device),
                        Timing.SystemClock, WindowsWifi.Nearby, WindowsWifi.Signal));
            };
            web.ContentLoading += (_, args) =>
            {
                // Invalidate the previous page at navigation start, then admit messages
                // only once the new local document replaces it, before DOM scripts run.
                if (!args.IsErrorPage) currentDocument?.ContentLoading(args.NavigationId);
            };
            web.FrameNavigationStarting += (_, args) => args.Cancel = true;
            web.PermissionRequested += (_, args) => args.State = CoreWebView2PermissionState.Deny;
            web.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All,
                                               CoreWebView2WebResourceRequestSourceKinds.All);
            web.WebResourceRequested += (_, args) => Resource(env, args);
            web.WebMessageReceived += Message;
            web.NavigationCompleted += async (_, args) =>
            {
                if (currentDocument?.NavigationId != args.NavigationId) return;
                if (!args.IsSuccess)
                {
                    Fail($"Impossible d’ouvrir l’interface de TP85 Tool ({args.WebErrorStatus}).");
                    return;
                }
                try
                {
                    var version = typeof(Program).Assembly.GetName().Version!.ToString(3);
                    await web.ExecuteScriptAsync($"document.getElementById('app-version').textContent='v{version}'");
                    if (check) await CheckWindow(web);
                }
                catch (Exception) { if (!Unavailable) Fail("Impossible de finaliser le chargement de la fenêtre."); }
            };
            web.ProcessFailed += (_, args) =>
            {
                if (args.ProcessFailedKind is CoreWebView2ProcessFailedKind.BrowserProcessExited
                    or CoreWebView2ProcessFailedKind.RenderProcessExited)
                {
                    Fail("L’interface a été interrompue. Relisez les réglages de l’imprimante avant tout nouvel envoi.");
                }
            };
            web.Navigate(Page);
            if (!check) _ = MonitorUpdates(web, updates.Token);
        }
        catch (WebView2RuntimeNotFoundException)
        {
            Fail("Installez Microsoft Edge WebView2 Runtime (Evergreen) depuis le site de Microsoft, puis relancez TP85 Tool.");
        }
        catch (Exception error)
        {
            if (!IsDisposed) Fail($"Impossible de démarrer l’interface. Vérifiez Microsoft Edge WebView2 Runtime ({error.HResult:X8}).");
        }
    }

    // Serve only the application's embedded content. No HTTP listener or files on disk.
    private static void Resource(CoreWebView2Environment env, CoreWebView2WebResourceRequestedEventArgs args)
    {
        string uri = args.Request.Uri;
        string? mime = uri switch
        {
            Page => "text/html",
            Origin + "assets/style.css" => "text/css",
            Origin + "assets/app.js" or Origin + "assets/icons.js" => "text/javascript",
            Origin + "assets/printer.svg" => "image/svg+xml",
            _ => null
        };
        Stream? data = mime == null ? null : typeof(Program).Assembly.GetManifestResourceStream(uri[Origin.Length..]);
        args.Response = data == null ? env.CreateWebResourceResponse(null, 404, "Not Found", "") :
            env.CreateWebResourceResponse(data, 200, "OK",
                $"Content-Type: {mime}; charset=utf-8\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n");
    }

    private bool ConfirmWifi(ActiveWifi network, UsbDevice device)
    {
        string warning = network.Auth == "OPEN"
            ? "Ce réseau est ouvert. Les échanges Wi-Fi ne sont pas chiffrés."
            : "Si Windows l’autorise, TP85 Tool lira le mot de passe de ce réseau et le transmettra à cette imprimante par USB.";
        return MessageBox.Show(this,
            $"Réseau Wi-Fi « {network.Ssid} » ({network.Auth})\nImprimante USB {device.Id}\n\n" +
            warning + "\nLes réglages Wi-Fi seront remplacés. L’adresse IP sera automatique (DHCP). " +
            "Le réseau doit être disponible en 2,4 GHz.\n\nContinuer ?",
            "Partager le Wi-Fi avec cette imprimante ?", MessageBoxButtons.YesNo,
            MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) == DialogResult.Yes;
    }

    private async void Message(object? sender, CoreWebView2WebMessageReceivedEventArgs args)
    {
        try
        {
            if (Unavailable || currentDocument is not { Loaded: true } document ||
                args.Source != Page || view.CoreWebView2?.Source != Page) return;
            await DispatchMessage(document, args.WebMessageAsJson);
        }
        catch (Exception error) when (error is InvalidOperationException or System.Runtime.InteropServices.COMException)
        {
            // WebView2 can be disposed or disconnected while delivering a reply.
        }
    }

    private async Task DispatchMessage(LocalDocument document, string json)
    {
        bool Current() => document == currentDocument && !Unavailable;
        if (!Current()) return;
        long started = Environment.TickCount64;
        int id = 0;
        Reply reply;
        try
        {
            if (json.Length > 65536) return;
            using var envelope = JsonDocument.Parse(json);
            var root = envelope.RootElement;
            if (!root.TryGetProperty("id", out var number) || !number.TryGetInt32(out id) || id < 1 ||
                !root.TryGetProperty("body", out var body) || body.ValueKind != JsonValueKind.Object) return;
            if (state.SharePending) throw new Issue("Partage du Wi-Fi en cours.", "busy");
            switch (body.Text("action"))
            {
                case "copy":
                    Clipboard.SetText(body.Text("text"));
                    reply = new(true, new { });
                    break;
                case "writing":
                    writing = body.Flag("active");
                    reply = new(true, new { });
                    break;
                case "computer_wifi_preview": case "computer_wifi_apply": case "computer_wifi_networks":
                case "computer_wifi_signal":
                    bool isSignal = body.Text("action") == "computer_wifi_signal";
                    bool listing = body.Text("action") == "computer_wifi_networks" || isSignal;
                    bool Local() => TP85.WindowState.StillLocal(Current, () => view.CoreWebView2?.Source == Page);
                    bool Ready() => Local() && Form.ActiveForm == this;
                    bool Valid() => listing ? Local() && Visible && WindowState != FormWindowState.Minimized : Ready();
                    bool SafeInvoke(Func<bool> action)
                    {
                        if (!IsHandleCreated || IsDisposed) return false;
                        try { return (bool)Invoke(action); }
                        catch (Exception ex) when (ex is ObjectDisposedException or InvalidOperationException) { return false; }
                    }
                    if (document.Wifi is not {} wifi || !Ready()) throw new Issue("Fenêtre inactive.", "cancelled");
                    if (writing) throw new Issue("Enregistrement en cours.", "busy");
                    var result = await state.ShareAsync(queue, Current, () =>
                        Task.Run(() => isSignal
                            ? wifi.MeasureSignal(body, started, () => SafeInvoke(Valid))
                            : wifi.Run(body, started,
                                () => SafeInvoke(Valid),
                                (network, usb) => SafeInvoke(() => Ready() && Environment.TickCount64 - started < 45000 && ConfirmWifi(network, usb)),
                                active => SafeInvoke(() => { sharing = active && Current(); return true; }))));
                    if (result == null) return;
                    reply = result;
                    break;
                default:
                    await queue.WaitAsync();
                    try
                    {
                        if (!Current()) return;
                        reply = await Task.Run(() => service.Run(body));
                    }
                    finally { queue.Release(); }
                    break;
            }
        }
        catch (Issue error) { reply = Reply.Failure(error); }
        catch (Exception)
        {
            reply = Reply.Failure(new Issue("Requête indisponible. Réessayez."));
        }
        if (id > 0 && Current() && view.CoreWebView2 is { } web && TP85.WindowState.StillLocal(Current, () => web.Source == Page))
            web.PostWebMessageAsJson(JsonSerializer.Serialize(new { id, reply }));
    }

    // Manual smoke test for the published .exe. No printer is opened.
    private async Task CheckWindow(CoreWebView2 web)
    {
        try
        {
            for (int attempt = 0; attempt < 50; attempt++)
            {
                var ready = await web.ExecuteScriptAsync("""
                  Boolean(document.querySelector('.product img')?.naturalWidth &&
                      document.querySelector('nav svg') && getComputedStyle(document.body).display === 'grid' &&
                      document.getElementById('link-text')?.textContent.includes('attente') &&
                      document.getElementById('computer-wifi')?.hidden === true &&
                      document.getElementById('app-version')?.textContent.startsWith('v') &&
                      document.getElementById('save').disabled && !document.getElementById('device-hint').hidden)
                  """);
                if (ready == "true")
                {
                    ExitCode = 0;
                    Close();
                    return;
                }
                await Task.Delay(150);
            }
            Fail("Contrôle WebView2 en échec. Vérifiez les ressources et la communication avec le moteur.");
        }
        catch (Exception e) { if (!IsDisposed) Fail($"Échec WebView2 ({e.HResult:X8})."); }
    }
}
