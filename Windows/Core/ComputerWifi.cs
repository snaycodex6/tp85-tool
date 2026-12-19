using System.Text;
using System.Text.Json;

namespace TP85;

// Profile and adapter identity never go to the page. Only the current connection
// obtained from Windows can be passed to the password reader.
internal sealed record ActiveWifi(Guid Adapter, string Profile, string Ssid, string Auth, string Cipher, bool Transition = false)
{
    internal object Preview => new { ssid = Ssid, auth = Auth, encry = Cipher };

    internal sealed class Manual(string ssid) : Exception
    {
        internal object Suggestion => new { ssid, manual = "Windows indique WPA3. L’imprimante ne prend pas en charge le WPA3 seul. Si ce réseau accepte aussi WPA2 personnel en 2,4 GHz, saisissez son mot de passe. Sinon, choisissez un autre réseau." };
    }

    internal static ActiveWifi FromConnection(Guid adapter, string profile, ReadOnlySpan<byte> ssid,
        bool secured, bool enterprise, int authentication, int cipher, Func<ActiveWifi, bool>? checkTransition = null)
    {
        if (ssid.Length is < 1 or > 32 || ssid.ContainsAnyExceptInRange((byte)32, (byte)126) ||
            ssid.Contains((byte)'"') || ssid.Trim((byte)' ').IsEmpty)
            throw new Issue("Le nom du réseau actif est incompatible avec cette imprimante.", "computer_wifi");

        // DOT11_AUTH_ALGORITHM and DOT11_CIPHER_ALGORITHM, infrastructure only.
        string name = Encoding.ASCII.GetString(ssid);
        if (!enterprise && !secured && authentication == 1 && cipher == 0)
            return new(adapter, profile, name, "OPEN", "NONE");
        if (!enterprise && secured && authentication is 4 or 7 && cipher is 2 or 4)
            return new(adapter, profile, name, authentication == 4 ? "WPAPSK" : "WPA2PSK", cipher == 2 ? "TKIP" : "AES");
        if (!enterprise && secured && authentication == 9 && cipher == 4 && checkTransition != null)
        {
            var candidate = new ActiveWifi(adapter, profile, name, "WPA2PSK", "AES", Transition: true);
            if (profile.Length != 0 && checkTransition(candidate)) return candidate;
            throw new Manual(name);
        }
        throw new Issue("Choisissez un réseau ouvert ou WPA/WPA2 personnel compatible avec l’imprimante.", "computer_wifi");
    }
}

// Constructed for each authorized navigation, before scripts can send messages.
// The offline window never initializes its Wi-Fi controller.
internal sealed class LocalDocument(ulong navigationId, bool offline, Func<ComputerWifi> create)
{
    internal ulong NavigationId { get; } = navigationId;
    internal ComputerWifi? Wifi { get; } = offline ? null : create();
    internal bool Loaded { get; private set; }

    internal void ContentLoading(ulong id)
    {
        if (id == NavigationId) Loaded = true;
    }
}

// One instance per local document. Calls run serially on the printer worker.
// A switch that reattaches the printer requires a fresh preview.
internal sealed class ComputerWifi(Func<ActiveWifi> active, Func<ActiveWifi, string> readKey,
    Func<IReadOnlyList<UsbDevice>> devices, Func<UsbDevice, ITransport> open, Timing clock, Func<object> nearby,
    Func<string, object>? signal = null)
{
    private (ActiveWifi Network, UsbDevice Device)? preview;

    private static bool SameAttachment(UsbDevice saved, UsbDevice current) =>
        saved.Id == current.Id && saved.Session == current.Session && !string.IsNullOrWhiteSpace(saved.Session) &&
        string.Equals(saved.Path, current.Path, StringComparison.OrdinalIgnoreCase);

    private static Issue Changed() => new("L’imprimante USB a changé. Relisez son état.", "changed");
    private static Issue NetworkChanged() => new("Le réseau Wi-Fi actif a changé. Relancez l’aperçu.", "wifi_changed");
    private static Issue Cancelled() => new("Partage du Wi-Fi annulé ou expiré.", "cancelled");
    internal static Issue KeyUnavailable() => new("Clé indisponible dans Windows ou incompatible. Saisissez-la manuellement.", "wifi_key");

    internal Reply MeasureSignal(JsonElement request, long started, Func<bool> available)
    {
        try
        {
            if (request.ValueKind != JsonValueKind.Object) throw new Issue("Indiquez le nom du réseau Wi-Fi à mesurer.", "invalid");
            HashSet<string> allowed = ["action", "ssid", "verbose"];
            foreach (var field in request.EnumerateObject())
                if (!allowed.Remove(field.Name) || (field.Name == "verbose"
                    ? field.Value.ValueKind is not (JsonValueKind.True or JsonValueKind.False)
                    : field.Value.ValueKind != JsonValueKind.String))
                    throw new Issue("Requête de mesure invalide.", "invalid");
            if (request.Text("action") != "computer_wifi_signal")
                throw new Issue("Requête de mesure invalide.", "invalid");
            string ssid = request.Text("ssid");
            if (string.IsNullOrWhiteSpace(ssid))
                throw new Issue("Indiquez le nom du réseau Wi-Fi à mesurer.", "invalid");
            Settings.ValidateText(ssid, "Le nom du réseau", 32);
            if (!available() || clock.Now() - started >= 45000) throw Cancelled();
            if (signal == null) throw new Issue("Mesure du signal Wi-Fi indisponible.", "computer_wifi");
            var result = signal(ssid);
            if (!available() || clock.Now() - started >= 45000) throw Cancelled();
            return new(true, result);
        }
        catch (Issue error) { return Reply.Failure(error); }
        catch (Exception) { return Reply.Failure(new Issue("Impossible de mesurer le signal Wi-Fi.", "computer_wifi")); }
    }

    internal Reply Run(JsonElement request, long started, Func<bool> available,
                       Func<ActiveWifi, UsbDevice, bool> confirm, Action<bool> writing)
    {
        var previous = preview;
        preview = null;
        try
        {
            void CheckWindow(long limit)
            {
                if (!available() || clock.Now() - started >= limit) throw Cancelled();
            }
            CheckWindow(45000);
            bool apply = request.Text("action") == "computer_wifi_apply";
            bool list = request.Text("action") == "computer_wifi_networks";
            if (!apply && !list && request.Text("action") != "computer_wifi_preview") throw Cancelled();
            HashSet<string> allowed = ["action", "mode", "usb_id", "session", "verbose"];
            if (apply) allowed.UnionWith(["ssid", "auth", "encry"]);
            foreach (var field in request.EnumerateObject())
                if (!allowed.Remove(field.Name) || (field.Name == "verbose"
                    ? field.Value.ValueKind is not (JsonValueKind.True or JsonValueKind.False)
                    : field.Value.ValueKind != JsonValueKind.String)) throw Cancelled();
            string id = request.Text("usb_id"), session = request.Text("session");
            if (request.Text("mode") != "usb" || !id.Contains('@') || string.IsNullOrWhiteSpace(session))
                throw Changed();
            UsbDevice Selected()
            {
                var matches = devices().Where(d => d.Id == id).ToList();
                if (matches.Count != 1 || matches[0].Session != session) throw Changed();
                return matches[0];
            }
            var usb = Selected();
            if (list)
            {
                var networks = nearby();
                CheckWindow(45000);
                if (!SameAttachment(usb, Selected())) throw Changed();
                return new(true, networks);
            }
            if (!apply)
            {
                ActiveWifi network;
                try { network = active(); }
                catch (ActiveWifi.Manual manual)
                {
                    CheckWindow(45000);
                    return new(true, manual.Suggestion);
                }
                CheckWindow(45000);
                preview = (network, usb);
                return new(true, network.Preview);
            }
            if (previous is not { } saved || !SameAttachment(saved.Device, usb)) throw Changed();
            var wifi = saved.Network;
            if (wifi.Ssid != request.Text("ssid") || wifi.Auth != request.Text("auth") ||
                wifi.Cipher != request.Text("encry")) throw NetworkChanged();
            void Recheck(long limit)
            {
                CheckWindow(limit);
                try { if (active() != wifi) throw NetworkChanged(); }
                catch (ActiveWifi.Manual) { throw NetworkChanged(); }
                var current = Selected();
                if (!SameAttachment(usb, current) || current.Serial != usb.Serial ||
                    current.Name != usb.Name || current.Pair != usb.Pair) throw Changed();
                CheckWindow(limit);
            }
            Recheck(45000);
            if (!confirm(wifi, usb)) throw Cancelled();
            CheckWindow(45000);
            Recheck(60000);

            List<(string Name, string Value)> plan;
            try
            {
                var metadata = JsonSerializer.SerializeToElement(wifi.Preview);
                plan = Settings.Plan(metadata, false, wifi.Auth == "OPEN" ? "" : readKey(wifi));
            }
            catch (Exception) { throw KeyUnavailable(); }
            bool guarded = false;
            try
            {
                Recheck(60000);
                using var transport = open(usb);
                var printer = new Printer(transport, clock, _ => { });
                printer.Drain();
                return new(true, printer.Apply(plan, () =>
                {
                    Recheck(60000);
                    guarded = true;
                    writing(true);
                    CheckWindow(60000);
                }));
            }
            finally
            {
                plan.Clear();
                if (guarded) writing(false);
            }
        }
        catch (Issue error) { return Reply.Failure(error); }
        catch (Exception) { return Reply.Failure(new Issue("Wi-Fi de cet ordinateur indisponible. Utilisez la saisie manuelle.", "computer_wifi")); }
    }
}
