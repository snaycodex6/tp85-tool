using System.Buffers.Binary;
using System.Net;
using System.Text.Json;

namespace TP85;

internal sealed class Issue(string message, string code = "invalid") : Exception(message)
{
    public string Code { get; } = code;
}

internal static class Settings
{
    public static string Text(this JsonElement body, string name, string fallback = "")
    {
        if (!body.TryGetProperty(name, out var value)) return fallback;
        return value.ValueKind switch
        {
            JsonValueKind.String => value.GetString()!,
            JsonValueKind.Number when value.TryGetInt32(out int n) => n.ToString(),
            _ => fallback
        };
    }

    public static bool Flag(this JsonElement body, string name) =>
        body.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.True;

    public static void ValidateText(string text, string label, int limit = 255)
    {
        if (text.Length > limit || text.Any(c => c is < ' ' or > '~' or '"'))
            throw new Issue($"{label} doit comporter au plus {limit} caractères ASCII, sans accent, guillemet double ni retour à la ligne.");
    }

    public static void ValidateName(string name)
    {
        if (name.Length is < 1 or > 64 || name.Any(c => !char.IsAsciiLetterOrDigit(c) && c != '_'))
            throw new Issue("Nom de commande invalide.");
    }

    // IPAddress.TryParse alone also accepts legacy abbreviated, hex and octal addresses.
    private static bool ParseAddress(string value, out uint address)
    {
        address = 0;
        if (!IPAddress.TryParse(value, out var ip) || ip.AddressFamily != System.Net.Sockets.AddressFamily.InterNetwork
            || value != ip.ToString()) return false;
        address = BinaryPrimitives.ReadUInt32BigEndian(ip.GetAddressBytes());
        return true;
    }

    public static bool IPv4(string value) =>
        ParseAddress(value, out var address) && address >> 24 is > 0 and < 224 and not 127;

    public static bool MacAddress(string value)
    {
        var parts = value.Split(value.Contains(':') ? ':' : '-');
        if (parts.Length != 1 && (parts.Length != 6 || parts.Any(part => part.Length != 2))) return false;
        var hex = string.Concat(parts).ToUpperInvariant();
        return hex.Length == 12 && hex.All(char.IsAsciiHexDigit) && hex is not ("000000000000" or "FFFFFFFFFFFF");
    }

    public static string Auth(string value)
    {
        string token = new(value.ToUpperInvariant().Where(char.IsLetterOrDigit).ToArray());
        return token switch
        {
            "OPEN" or "NONE" => "OPEN",
            "SHARED" or "WEP" => "SHARED",
            "WPA" or "WPAPSK" => "WPAPSK",
            "WPA2" or "WPA2PSK" or "WPAWPA2PSK" or "WPAWPA2" or "WPAPSKWPA2PSK" => "WPA2PSK",
            _ => token
        };
    }

    public static bool Matches(string name, string expected, string actual)
    {
        if (name.EndsWith("_auth", StringComparison.Ordinal)) return Auth(expected) == Auth(actual);
        return expected.Equals(actual, name.EndsWith("_name", StringComparison.Ordinal)
            ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase);
    }

    private static void Subnet(string ip, string gateway, string mask)
    {
        if (!IPv4(gateway) || !ParseAddress(mask, out uint subnet))
            throw new Issue("Renseignez une passerelle et un masque IPv4 valides.");
        uint hosts = ~subnet;
        if (hosts < 3 || hosts == uint.MaxValue || (hosts & (hosts + 1)) != 0)
            throw new Issue("Masque de sous-réseau invalide.");
        ParseAddress(gateway, out uint router);
        ParseAddress(ip, out uint local);
        bool EndPoint(uint x) => (x & hosts) == 0 || (x & hosts) == hosts;
        if (local == router || (local & subnet) != (router & subnet) || EndPoint(local) || EndPoint(router))
            throw new Issue("L’adresse fixe et la passerelle doivent être distinctes et dans le même sous-réseau.");
    }

    // Ordered HPRT parameters. Validate everything before opening any transport.
    public static List<(string Name, string Value)> Plan(JsonElement request, bool ap, string? nativePassword = null)
    {
        string ssid = request.Text("ssid"), password = nativePassword ?? request.Text("password");
        if (string.IsNullOrWhiteSpace(ssid)) throw new Issue("Indiquez le nom du réseau Wi-Fi.");
        ValidateText(ssid, "Le nom du réseau", 32);
        var auth = request.Text("auth", ap && password == "" ? "OPEN" : "WPA2PSK").ToUpperInvariant();
        if (auth is not ("OPEN" or "WPA2PSK") && (ap || auth is not ("SHARED" or "WPAPSK")))
            throw new Issue("Sécurité Wi-Fi non prise en charge.");
        if (auth != "OPEN")
        {
            ValidateText(password, "Le mot de passe", 64);
            bool hex = password.All(char.IsAsciiHexDigit);
            if (auth == "SHARED")
            {
                if (password.Length is not (5 or 13) && !(hex && password.Length is 10 or 26))
                    throw new Issue("La clé WEP doit avoir 5 ou 13 caractères, ou 10 ou 26 chiffres hexadécimaux.");
            }
            else if (password.Length < 8 || (password.Length == 64 && !hex))
                throw new Issue("Utilisez 8 à 63 caractères, ou une clé de 64 chiffres hexadécimaux.");
        }

        string prefix = ap ? "wifi_ap_" : "wifi_sta_";
        List<(string, string)> plan = [("wifi_mode", ap ? "2" : "1"), (prefix + "name", ssid)];
        if (ap)
        {
            string ip = request.Text("ip_ap", "192.168.1.1").Trim();
            if (!IPv4(ip)) throw new Issue("Adresse IP du point d’accès invalide.");
            if (!int.TryParse(request.Text("channel", "6"), out int channel) || channel is < 1 or > 11)
                throw new Issue("Choisissez un canal de 1 à 11.");
            plan.AddRange([("wifi_ap_ip", ip), ("wifi_ap_channel", channel.ToString()), ("wifi_ap_auth", auth)]);
        }
        else
        {
            string ip = request.Text("static_ip").Trim();
            plan.Add(("wifi_dhcp", ip.Length == 0 ? "enable" : "disable"));
            if (ip != "")
            {
                if (!IPv4(ip)) throw new Issue("Adresse IP fixe invalide.");
                plan.Add(("wifi_sta_ip", ip));
                string gateway = request.Text("gateway").Trim(), mask = request.Text("netmask").Trim();
                Subnet(ip, gateway, mask);
                plan.AddRange([("wifi_gatew", gateway), ("wifi_netmask", mask)]);
            }
            string cipher = auth switch
            {
                "OPEN" => "NONE", "SHARED" => "WEP", _ => request.Text("encry", "AES").ToUpperInvariant()
            };
            if (auth.StartsWith("WPA", StringComparison.Ordinal) && cipher is not ("AES" or "TKIP"))
                throw new Issue("Chiffrement Wi-Fi non pris en charge.");
            plan.AddRange([("wifi_sta_auth", auth), ("wifi_sta_encry", cipher)]);
            if (auth == "SHARED")
            {
                string key = request.Text("wep_keyid", "1");
                if (key is not ("1" or "2" or "3" or "4")) throw new Issue("Indice de clé WEP invalide.");
                plan.Add(("wifi_wep_keyid", key));
            }
        }
        if (auth != "OPEN") plan.Add((prefix + "password", password));
        return plan;
    }
}
