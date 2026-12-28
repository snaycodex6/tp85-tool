using System.Text.Json;

namespace TP85;

internal sealed partial class Printer
{
    private string Setting(string name, int timeout = 700, bool readback = false) =>
        SettingValue(name, Get(name, timeout), readback);

    private static string SettingValue(string name, string reply, bool readback = false)
    {
        if (name.EndsWith("_name", StringComparison.Ordinal)) return reply;
        string text = reply.Trim();
        if (text is "-" or "?") return "";
        // A failed readback is not a write-only channel.
        if (!readback && text.ToUpperInvariant() is "OK" or "ERROR" or "FAIL" or "NG") return "";
        return text;
    }

    public Dictionary<string, object> Snapshot(UsbDevice? usb, bool extended, JsonElement? expected, bool links = false)
    {
        transport.Write([0x10, 4, 1]);
        bool responsive = Collect(1200, oneByte: true).Length != 0;
        string active = Interface();
        Dictionary<string, string> raw = new()
        {
            ["switch_wifi_eth"] = active,
            ["serial_no"] = Setting("serial_no", 800)
        };
        bool readOK;
        try { readOK = ReadWifi(expected == null ? 9000 : 4000); }
        catch (Issue error) when (error.Code == "module") { readOK = false; }

        string mac = raw["wifi_mac"] = Setting("wifi_mac");
        string wifiMode = raw["wifi_mode"] = Setting("wifi_mode");
        bool known = wifiMode is "1" or "2";
        bool module = Settings.MacAddress(mac) || (active == "wifi" && readOK && known);
        if (!responsive && !readOK && active == "" && !module && !known && raw["serial_no"] == "")
            throw new Issue("Aucune réponse de l’imprimante. Vérifiez l’alimentation et la connexion.", "timeout");

        List<string> keys = [];
        string Value(string key) => raw.GetValueOrDefault(key, "");
        if (active != "eth" && (readOK || (expected == null && module) || extended))
        {
            if (extended || wifiMode == "1")
            {
                raw["wifi_dhcp"] = Setting("wifi_dhcp");
                raw["wifi_sta_auth"] = Setting("wifi_sta_auth");
                keys.AddRange(["wifi_sta_name", "wifi_sta_encry", "wifi_sta_ip"]);
                if (extended || raw["wifi_dhcp"] == "disable") keys.AddRange(["wifi_gatew", "wifi_netmask"]);
                if (Settings.Auth(raw["wifi_sta_auth"]) == "SHARED") keys.Add("wifi_wep_keyid");
            }
            if (extended || wifiMode == "2")
                keys.AddRange(["wifi_ap_name", "wifi_ap_ip", "wifi_ap_auth", "wifi_ap_channel"]);
        }
        if (extended) keys.AddRange(["model", "version", "wifi_version"]);
        if (active == "eth" || extended)
            keys.AddRange(["eth_dhcp", "eth_ip", "eth_mask", "eth_gateway", "eth_mac"]);
        bool emptyCipher = false;
        foreach (string key in keys)
        {
            if (key == "wifi_sta_encry")
            {
                Send("getval", key);
                var packet = ResponsePacket(700);
                emptyCipher = packet.EmptyValue;
                raw[key] = SettingValue(key, packet.Text);
            }
            else raw[key] = Setting(key);
        }
        if ((extended || links) && (expected == null || readOK))
        {
            raw["bt_name"] = Setting("bt_name", 250);
            raw["bt_status"] = Setting("bt_status", 250);
            if (raw["bt_status"] == "") raw["bt_connected"] = Setting("bt_connected", 250);
        }

        string mode = active == "eth" || !readOK ? "" : wifiMode switch { "1" => "client", "2" => "ap", _ => "" };
        string prefix = mode == "client" ? "wifi_sta_" : "wifi_ap_";
        string ip = Value(prefix + "ip");
        Dictionary<string, object> result = new()
        {
            ["raw"] = raw, ["via"] = transport.Description, ["alive"] = true, ["escpos_responsive"] = responsive, ["interface"] = active,
            ["escpos_serial"] = links && usb != null && mode == "client" && Settings.IPv4(ip) ? EscposSerial() : "",
            ["model"] = usb?.Name ?? Value("model"), ["readOK"] = readOK,
            ["serial"] = raw["serial_no"] != "" ? raw["serial_no"] : usb?.Serial ?? "",
            ["wifi_module"] = module, ["auth"] = Settings.Auth(Value("wifi_sta_auth")), ["cipher_unreported"] = emptyCipher,
            ["wifi_mac"] = Settings.MacAddress(mac) ? mac : "", ["mode"] = mode,
            ["ssid"] = mode != "" ? Value(prefix + "name") : "",
            ["ip"] = mode != "" && Settings.IPv4(ip) ? ip : "",
            ["eth_ip"] = Settings.IPv4(Value("eth_ip")) ? Value("eth_ip") : "",
            ["eth_mac"] = Settings.MacAddress(Value("eth_mac")) ? Value("eth_mac") : "",
            ["eth_gateway"] = Settings.IPv4(Value("eth_gateway")) ? Value("eth_gateway") : "",
            ["eth_dhcp"] = Value("eth_dhcp"), ["eth_mask"] = Value("eth_mask")
        };
        if (expected is {} fields) Verify(fields, result, raw, readOK && active != "eth");
        return result;
    }

    private static void Verify(JsonElement expected, Dictionary<string, object> result,
                               Dictionary<string, string> raw, bool readable)
    {
        if (expected.ValueKind != JsonValueKind.Object || expected.Text("wifi_mode") is not ("1" or "2"))
            throw new Issue("Vérification impossible. Relisez la configuration.");
        string[] required = expected.Text("wifi_mode") == "1"
            ? ["wifi_sta_name", "wifi_sta_auth", "wifi_dhcp"] : ["wifi_ap_name", "wifi_ap_auth", "wifi_ap_ip"];
        if (required.Any(key => expected.Text(key) == "")) throw new Issue("Réglages à contrôler incomplets.");

        List<string> missing = [], different = [];
        foreach (var field in expected.EnumerateObject())
        {
            if (field.Value.ValueKind != JsonValueKind.String) throw new Issue("Réglages à contrôler invalides.");
            string name = field.Name;
            string actual = raw.GetValueOrDefault(name, "");
            // TP85H can answer with a single NUL. Silence, refusal and a
            // different nonempty cipher are never treated as that response.
            if (actual == "" && name == "wifi_sta_encry" && expected.Text("wifi_mode") == "1" &&
                (expected.Text("wifi_sta_auth") == "OPEN" || (result["cipher_unreported"] is true &&
                 expected.Text("wifi_sta_auth") is "WPAPSK" or "WPA2PSK" && field.Value.GetString() is "AES" or "TKIP"))) continue;
            if (actual == "") missing.Add(name);
            else if (!Settings.Matches(name, field.Value.GetString()!, actual)) different.Add(name);
        }
        result["missing"] = missing.Order(StringComparer.Ordinal).ToArray();
        result["mismatched"] = different.Order(StringComparer.Ordinal).ToArray();
        result["verified"] = readable && missing.Count == 0 && different.Count == 0;
    }

    public object Switch(string target)
    {
        if (target is not ("eth" or "wifi")) throw new Issue("Interface inconnue.");
        string current = Interface();
        if (current == "") throw new Issue("Cette imprimante ne propose pas de sélecteur Ethernet / Wi-Fi.", "module");
        if (current == target) return new { pending = false, @interface = current };
        Send("setval", "switch_wifi_eth", target);
        try
        {
            string response = Response();
            if (response != "" && !Ok(response))
                throw new Issue("L’imprimante a refusé le changement d’interface.", "refused");
            string reset = Action("reset_printer", 1400);
            if (reset != "" && !Ok(reset)) throw new Issue("L’imprimante a refusé le redémarrage.", "refused");
        }
        catch (Issue e) when (e.Code is "absent" or "disconnected") { /* May already be restarting. */ }
        return new { pending = true, @interface = target };
    }

    public object Apply(List<(string Name, string Value)> plan, Action? beforeWrite = null)
    {
        string active = Interface();
        if (active == "eth")
            throw new Issue("L’interface Ethernet est encore active. Activez le Wi-Fi par USB.", "ethernet");
        if (!ReadWifi() || active == "")
        {
            string mac = Setting("wifi_mac", 1000), mode = Setting("wifi_mode", 1000);
            if (!Settings.MacAddress(mac) || mode is not ("1" or "2"))
                throw new Issue("Le module Wi-Fi ne répond pas. Aucun réglage envoyé.", "module");
        }
        Dictionary<string, string> expected = [];
        if (active == "wifi") expected["switch_wifi_eth"] = "wifi";
        beforeWrite?.Invoke();
        foreach (var (name, value) in plan)
        {
            bool secret = name.Contains("password", StringComparison.Ordinal);
            if (!secret) expected[name] = value;
            Send("setval", name, value);
            string reply = Response(name == "wifi_ap_channel" ? 600 : 1800);
            if (Ok(reply)) continue;
            if (reply != "")
                throw new Issue($"L’imprimante a refusé le paramètre {name}. Enregistrement interrompu.", "refused");
            // An unacknowledged secret must never be read back or sent a second time.
            if (secret)
                throw new Issue("Le module n’a pas confirmé le mot de passe. Enregistrement interrompu.", "unconfirmed");
            string actual = Setting(name, 1000, readback: true);
            if (!Settings.Matches(name, value, actual) && !(name == "wifi_ap_channel" && actual == ""))
                throw new Issue($"Le paramètre {name} n’a pas été confirmé. Enregistrement interrompu.", "unconfirmed");
        }
        Send("do", "wifi_update_params");
        string answer;
        try { answer = Response(9000); }
        catch (Issue e) when (e.Code is "absent" or "disconnected") { answer = ""; }
        if (answer != "" && !Ok(answer))
            throw new Issue("L’imprimante a refusé l’enregistrement des paramètres Wi-Fi.", "refused");
        return new { pending = true, acknowledged = Ok(answer), expected };
    }
}
