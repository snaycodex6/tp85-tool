using System.Text.Json;
using TP85;

// No calls to wlanapi or WebView2. Simulated user, network and USB session.
internal sealed class Sharing
{
    internal const string Sentinel = "fake-sharing-key-42";
    internal static readonly ActiveWifi Personal = ActiveWifi.FromConnection(
        Guid.Empty, "Profil local", " Cafe "u8, true, false, 7, 4);
    internal ActiveWifi Network = Personal;
    internal UsbDevice Device = Simulation.First;
    internal readonly Simulation Printer = new();
    internal readonly List<bool> Guard = [];
    internal int Reads, Prompts, Queries, Opens, Scans;
    internal bool Accept = true;
    internal Action? OnPrompt, OnRead, OnQuery, OnAvailable;
    internal LocalDocument? Current;
    internal readonly LocalDocument Document;

    internal static string ProfileXml(string locked, string profile, string ssid, string oneX = "<useOneX>false</useOneX>")
    {
        return  $"""
            <WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1">
            <name>{profile}</name><SSIDConfig><SSID><hex>{ssid}</hex></SSID></SSIDConfig>
            <MSM><security><authEncryption><authentication>WPA2PSK</authentication>
            <encryption>AES</encryption>{oneX}</authEncryption>
            <sharedKey><keyType>passPhrase</keyType>{locked}
            <keyMaterial>{Sharing.Sentinel}</keyMaterial></sharedKey></security></MSM></WLANProfile>
            """;
    }

    internal Sharing()
    {
        Document = Current = new LocalDocument(1, false, () => new ComputerWifi(() =>
        {
            Queries++;
            OnQuery?.Invoke();
            return Network;
        }, network =>
        {
            Reads++;
            OnRead?.Invoke();
            return Sentinel;
        }, () => [Device], _ => { Opens++; return Printer; }, Printer.Clock, () =>
        {
            Scans++;
            return new { networks = new[] { new { ssid = "Local", security = "WPA2PSK", extra = "AES" } } };
        }));
        Document.ContentLoading(1);
        var detect = Printer.Service.Run(JsonSerializer.SerializeToElement(new { action = "detect_usb" }));
        if (!detect.ok || Current != Document || !Document.Loaded || Document.Wifi == null) throw new Exception("Détection initiale perdue.");
    }

    internal JsonElement Call(bool apply, string? error = null, object? extra = null)
    {
        var request = new Dictionary<string, object>
        {
            ["action"] = apply ? "computer_wifi_apply" : "computer_wifi_preview",
            ["mode"] = "usb", ["usb_id"] = Device.Id, ["session"] = Device.Session, ["verbose"] = true
        };
        if (apply)
        {
            request["ssid"] = Network.Ssid;
            request["auth"] = Network.Auth;
            request["encry"] = Network.Cipher;
        }
        if (extra != null)
            foreach (var item in JsonSerializer.SerializeToElement(extra).EnumerateObject()) request[item.Name] = item.Value;
        var reply = Document.Wifi!.Run(JsonSerializer.SerializeToElement(request), Printer.Time,
            () => { OnAvailable?.Invoke(); return Current == Document; }, (network, usb) =>
            {
                Prompts++;
                OnPrompt?.Invoke();
                return Accept;
            }, Guard.Add);
        string json = JsonSerializer.Serialize(reply);
        if (json.Contains(Sentinel) || json.Contains("Profil local") || json.Contains("wifi_sta_password"))
            throw new Exception("Donnée privée dans la réponse.");
        var data = JsonSerializer.SerializeToElement(reply.data);
        if (reply.ok != (error == null) || (error != null && data.Text("code") != error))
            throw new Exception($"Résultat inattendu du partage ({data.Text("code")}).");
        return data;
    }
}
