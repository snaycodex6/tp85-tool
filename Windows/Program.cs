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
                .DistinctBy(d => d.ip).ToArray();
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
    private bool writing;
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
        ClientSize = new Size(990, 670);
        MinimumSize = SizeFromClientSize(new Size(790, 555));
        Controls.Add(view);
        Shown += Start;
        FormClosing += (_, e) =>
        {
            if (writing && MessageBox.Show(this, "Les réglages sont encore en cours de vérification. Quitter quand même ?",
                "Enregistrement en cours", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2)
                != DialogResult.Yes) e.Cancel = true;
        };
    }

    private void Fail(string message)
    {
        ExitCode = 2;
        if (check) Console.Error.WriteLine(message);
        else MessageBox.Show(this, message, Text, MessageBoxButtons.OK, MessageBoxIcon.Error);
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
            web.NavigationStarting += (_, args) => args.Cancel = args.Uri != Page;
            web.FrameNavigationStarting += (_, args) => args.Cancel = true;
            web.PermissionRequested += (_, args) => args.State = CoreWebView2PermissionState.Deny;
            web.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All,
                                               CoreWebView2WebResourceRequestSourceKinds.All);
            web.WebResourceRequested += (_, args) => Resource(env, args);
            web.WebMessageReceived += Message;
            web.NavigationCompleted += async (_, args) =>
            {
                if (!args.IsSuccess)
                {
                    Fail($"Impossible d’ouvrir l’interface de TP85 Tool ({args.WebErrorStatus}).");
                    return;
                }
                if (check) await CheckWindow(web);
            };
            web.ProcessFailed += (_, args) =>
            {
                if (args.ProcessFailedKind is CoreWebView2ProcessFailedKind.BrowserProcessExited
                    or CoreWebView2ProcessFailedKind.RenderProcessExited)
                {
                    writing = false;
                    Fail("L’interface a été interrompue. Relisez les réglages de l’imprimante avant tout nouvel envoi.");
                }
            };
            web.Navigate(Page);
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

    private async void Message(object? sender, CoreWebView2WebMessageReceivedEventArgs args)
    {
        if (args.Source != Page || view.CoreWebView2.Source != Page) return;
        int id = 0;
        Reply reply;
        try
        {
            string json = args.WebMessageAsJson;
            if (json.Length > 65536) return;
            using var envelope = JsonDocument.Parse(json);
            var root = envelope.RootElement;
            if (!root.TryGetProperty("id", out var number) || !number.TryGetInt32(out id) || id < 1 ||
                !root.TryGetProperty("body", out var body) || body.ValueKind != JsonValueKind.Object) return;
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
                default:
                    await queue.WaitAsync();
                    try { reply = await Task.Run(() => service.Run(body)); }
                    finally { queue.Release(); }
                    break;
            }
        }
        catch (Exception)
        {
            reply = Reply.Failure(new Issue("Requête indisponible. Réessayez."));
        }
        if (id > 0 && !IsDisposed && view.CoreWebView2?.Source == Page)
            view.CoreWebView2.PostWebMessageAsJson(JsonSerializer.Serialize(new { id, reply }));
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
