using System.Text;

namespace TP85;

internal interface ITransport : IDisposable
{
    string Description { get; }
    void Write(byte[] bytes);
    byte[] Read(int milliseconds);
}

internal record Timing(Func<long> Now, Action<int> Sleep)
{
    public static readonly Timing SystemClock = new(() => Environment.TickCount64, Thread.Sleep);
}

// Synchronous protocol on the printer worker. An empty USB packet is not EOF.
internal sealed partial class Printer(ITransport transport, Timing clock, Action<string> log)
{
    internal const string Prefix = "\u001b\u001c& V1 ";
    private static readonly UTF8Encoding Utf8 = new(false, true);

    public void Drain()
    {
        long end = clock.Now() + 450, quiet = clock.Now() + 115;
        while (clock.Now() < quiet)
        {
            if (clock.Now() >= end)
                throw new Issue("L’imprimante émet en continu. Réessayez après l’impression.", "busy");
            if (transport.Read(25).Length == 0) clock.Sleep(10);
            else quiet = clock.Now() + 115;
        }
    }

    private byte[] Collect(int timeout, bool scan = false, bool oneByte = false)
    {
        long end = clock.Now() + timeout, quiet = end;
        using var buffer = new MemoryStream();
        bool hasRow = false;
        while (true)
        {
            int remaining = (int)(Math.Min(end, quiet) - clock.Now());
            if (remaining <= 0) break;
            var bytes = transport.Read(Math.Min(remaining, 100));
            if (bytes.Length == 0)
            {
                clock.Sleep(Math.Min(remaining, 12));
                continue;
            }
            if (buffer.Length + bytes.Length > 131072)
                throw new Issue("La réponse de l’imprimante est trop longue.", "protocol");
            buffer.Write(bytes);
            if (oneByte) break;
            if (scan)
            {
                // Initial OK or NUL can precede the first scan row by several seconds.
                hasRow |= bytes.Contains((byte)9);
                if (hasRow) quiet = clock.Now() + 1200;
            }
            else
            {
                if (bytes[^1] == 0 || buffer.GetBuffer().AsSpan(0, (int)buffer.Length).EndsWith("\r\n"u8)) break;
                quiet = clock.Now() + 180;
            }
        }
        return buffer.ToArray();
    }

    public void Send(string verb, string name, string? value = null)
    {
        Settings.ValidateName(name);
        string header = $"{Prefix}{verb} \"{name}\"";
        log($"{verb} {name}"); // Never include values, packet dumps or password echoes.
        if (value == null)
        {
            transport.Write(Encoding.ASCII.GetBytes(header + "\r\n"));
            return;
        }
        Settings.ValidateText(value, "La valeur");
        // Avoid immutable strings containing the whole command and its password.
        byte[] frame = new byte[header.Length + 2 + value.Length + 3];
        try
        {
            int position = Encoding.ASCII.GetBytes(header + " \"", frame);
            position += Encoding.ASCII.GetBytes(value, frame.AsSpan(position));
            "\"\r\n"u8.CopyTo(frame.AsSpan(position));
            transport.Write(frame);
        }
        finally { System.Security.Cryptography.CryptographicOperations.ZeroMemory(frame); }
    }

    private static string Decode(byte[] bytes)
    {
        try { return Utf8.GetString(bytes); }
        catch (DecoderFallbackException) { return Encoding.Latin1.GetString(bytes); }
    }

    public string Response(int timeout = 1400)
    {
        var bytes = Collect(timeout);
        log($"Réponse · {bytes.Length} octet(s)");
        return Decode(bytes).Trim('\0', '\r', '\n');
    }

    public string Get(string name, int timeout = 1000)
    {
        Send("getval", name);
        return Response(timeout);
    }

    public string Action(string name, int timeout = 9000)
    {
        Send("do", name);
        return Response(timeout);
    }

    public static bool Ok(string response)
    {
        var parts = response.Replace('\0', ' ').Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        return parts.Length != 0 && parts.All(p => p.Equals("OK", StringComparison.OrdinalIgnoreCase));
    }

    private string Interface()
    {
        string mode = Setting("switch_wifi_eth", 750).ToLowerInvariant();
        return mode is "eth" or "wifi" ? mode : "";
    }

    private bool ReadWifi()
    {
        string answer = Action("wifi_read_params");
        if (answer == "") return false;
        if (!Ok(answer)) throw new Issue("L’imprimante refuse la lecture du module Wi-Fi. Vérifiez son interface active.", "module");
        return true;
    }

    public object Scan()
    {
        if (Interface() == "eth")
            throw new Issue("Activez le Wi-Fi de l’imprimante avant la recherche.", "ethernet");
        Send("do", "wifi_scan");
        string response = Decode(Collect(16000, scan: true));
        if (response.Length == 0)
            throw new Issue("La recherche Wi-Fi n’a pas répondu. Essayez la saisie manuelle.", "scan");
        HashSet<(string, string)> seen = [];
        List<object> networks = [];
        foreach (var line in response.Split(['\r', '\n', '\0'], StringSplitOptions.RemoveEmptyEntries))
        {
            var columns = line.Split('\t');
            if (columns.Length < 3) continue;
            string ssid = columns[1], auth = columns[2].Trim();
            string security = Settings.Auth(auth);
            if (string.IsNullOrWhiteSpace(ssid) || Utf8.GetByteCount(ssid) > 32 || !seen.Add((ssid, security))) continue;
            networks.Add(new { ssid, auth, security, extra = string.Join(' ', columns.Skip(3)) });
        }
        if (networks.Count == 0 && response.Contains("ERROR", StringComparison.OrdinalIgnoreCase))
            throw new Issue("Le module n’a pas pu rechercher les réseaux. Saisissez le nom manuellement.", "module");
        return new { networks };
    }
}
