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

    private byte[] Collect(int timeout, bool scan = false, bool oneByte = false, int idle = 180)
    {
        long end = clock.Now() + timeout, quiet = end;
        using var buffer = new MemoryStream();
        bool hasRow = false;
        int lineStart = 0;
        while (true)
        {
            int remaining = (int)(Math.Min(end, quiet) - clock.Now());
            if (remaining <= 0)
            {
                if (scan && quiet < end && lineStart < buffer.Length)
                {
                    // Handle an unterminated final row without accepting an early OK.
                    string tail = Decode(buffer.GetBuffer().AsSpan(lineStart, (int)buffer.Length - lineStart));
                    if (ScanRow(tail) == null && !ScanFailure(tail))
                    {
                        quiet = end;
                        continue;
                    }
                }
                break;
            }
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
                // OK, a table header or the first fragment can precede the list by seconds.
                var data = buffer.GetBuffer().AsSpan(0, (int)buffer.Length);
                for (int i = data.Length - bytes.Length; i < data.Length; i++)
                {
                    if (data[i] is not (0 or 10 or 13)) continue;
                    if (!hasRow && i > lineStart)
                    {
                        string line = Decode(data[lineStart..i]);
                        hasRow = ScanRow(line) != null || ScanFailure(line);
                    }
                    lineStart = i + 1;
                }
                quiet = lineStart < data.Length ? clock.Now() + 2400 : hasRow ? clock.Now() + 1200 : end;
            }
            else
            {
                if (bytes[^1] == 0 || buffer.GetBuffer().AsSpan(0, (int)buffer.Length).EndsWith("\r\n"u8)) break;
                quiet = clock.Now() + idle;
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

    private static string Decode(ReadOnlySpan<byte> bytes)
    {
        try { return Utf8.GetString(bytes); }
        catch (DecoderFallbackException) { return Encoding.Latin1.GetString(bytes); }
    }

    private (string Text, bool EmptyValue) ResponsePacket(int timeout)
    {
        var bytes = Collect(timeout);
        log($"Réponse · {bytes.Length} octet(s)");
        return (Decode(bytes).Trim('\0', '\r', '\n'), bytes.Length != 0 && bytes.All(b => b is 0 or 13 or 10));
    }

    public string Response(int timeout = 1400) => ResponsePacket(timeout).Text;

    public string Get(string name, int timeout = 1000)
    {
        Send("getval", name);
        return Response(timeout);
    }

    // ESC/POS GS I 68. Require a complete serial frame, including the NUL.
    internal string EscposSerial()
    {
        transport.Write([0x1d, 0x49, 68]);
        var frame = Collect(1100, idle: 350);
        if (frame.Length is < 3 or > 66 || frame[0] != 0x5f || frame[^1] != 0) return "";
        var id = frame.AsSpan(1, frame.Length - 2);
        return id.ContainsAnyExceptInRange((byte)33, (byte)126) ? "" : Encoding.ASCII.GetString(id);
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

    private bool ReadWifi(int timeout = 9000)
    {
        string answer = Action("wifi_read_params", timeout);
        if (answer == "") return false;
        if (!Ok(answer)) throw new Issue("L’imprimante refuse la lecture du module Wi-Fi. Vérifiez son interface active.", "module");
        return true;
    }

    // Scan labels combine authentication and cipher on some modules. Never
    // accept a PSK configuration solely because the label starts with WPA.
    private static string ScanAuth(string value)
    {
        string token = Settings.Auth(value.ToUpperInvariant().Replace("[ESS]", "").Replace("[WPS]", ""));
        foreach (string suffix in new[] { "TKIPAES", "AESTKIP", "TKIPCCMP", "CCMPTKIP", "CCMP", "AES", "TKIP" })
        {
            if (!token.EndsWith(suffix, StringComparison.Ordinal)) continue;
            token = token[..^suffix.Length];
            break;
        }
        return token switch
        {
            "OPENNONE" => "OPEN",
            "OPENWEP" => "SHARED",
            "WPAPERSONAL" => "WPAPSK",
            "WPA2PERSONAL" or "WPAWPA2PERSONAL" or "WPA2WPA3" or "WPA2WPA3PERSONAL" or "WPA2WPA3PSK"
                or "WPA2PSKWPA3SAE" or "WPA2PSKSAE" or "WPA2WPA3PSKSAE" or "WPA1PSKWPA2PSK"
                or "WPA2PSKWPA3PSK" or "WPA2PSKWPA3" => "WPA2PSK",
            _ => Settings.Auth(token)
        };
    }

    private sealed record ScanResult(string ssid, string auth, string security, string extra);

    private static ScanResult? ScanRow(string line)
    {
        if (line.Length == 0 || Utf8.GetByteCount(line) > 1024) return null;
        char delimiter = line.Contains('\t') ? '\t' : line.FirstOrDefault(c => c is ',' or ';' or '|');
        if (delimiter == '\0') return null;
        string[] columns = line.Split(delimiter);
        if (columns.Length < 2) return null;
        static bool SecurityColumn(string value)
        {
            string token = ScanAuth(value);
            return new[] { "WPA", "OPEN", "SHARED", "WEP", "OWE" }.Any(p => token.StartsWith(p, StringComparison.Ordinal));
        }
        bool preAddressOrSignal = columns.Length > 3 && SecurityColumn(columns[3]) &&
            (Settings.MacAddress(columns[2]) || int.TryParse(columns[2], out _));
        bool openWithCipher = columns.Length > 2 && ScanAuth(columns[1]) == "OPEN" &&
            columns[2].Trim().ToUpperInvariant() is "NONE" or "WEP" &&
            !int.TryParse(columns[0], out _) && !Settings.MacAddress(columns[0]);
        bool indexed = columns.Length > 2 && !openWithCipher &&
            (preAddressOrSignal || SecurityColumn(columns[2]) || !SecurityColumn(columns[1]));
        int index = indexed ? 1 : 0;
        if (columns.Length <= index + 1) return null;
        string ssid = columns[index];
        int authIndex = index + 1;
        if (delimiter != '\t' && ssid.StartsWith('"'))
        {
            int last = Array.FindIndex(columns, ssid.Length == 1 ? index + 1 : index, col => col.EndsWith('"'));
            if (last == -1 || last + 1 >= columns.Length) return null;
            ssid = string.Join(delimiter, columns[index..(last + 1)])[1..^1];
            string[] rebuilt = new string[columns.Length - (last - index)];
            Array.Copy(columns, 0, rebuilt, 0, index);
            rebuilt[index] = ssid;
            Array.Copy(columns, last + 1, rebuilt, index + 1, columns.Length - last - 1);
            columns = rebuilt;
        }
        bool addressOrSignal = columns.Length > index + 2 && SecurityColumn(columns[index + 2]) &&
            (Settings.MacAddress(columns[index + 1]) || int.TryParse(columns[index + 1], out _));
        if (addressOrSignal) authIndex++;
        if (authIndex >= columns.Length) return null;
        string auth = columns[authIndex].Trim(), security = ScanAuth(auth);
        if (security == "OPEN" && columns.Length > authIndex + 1 && columns[authIndex + 1].Trim().ToUpperInvariant() == "WEP")
            security = "SHARED";
        if (string.IsNullOrWhiteSpace(ssid) || Utf8.GetByteCount(ssid) > 32 ||
            security is "" or "SSID" or "AUTH" or "AUTHMODE" or "SECURITY" or "AUTHENTICATION" ||
            (columns.Take(2).Any(col => col.Trim().ToUpperInvariant() == "SSID") && !SecurityColumn(auth)) ||
            (!(indexed && delimiter == '\t') && !SecurityColumn(auth))) return null;
        return new(ssid, auth, security, string.Join(' ', columns.Skip(authIndex + 1)));
    }

    private static bool ScanFailure(string line) => line.Trim().ToUpperInvariant() is "ERROR" or "FAIL" or "NG";

    public object Scan()
    {
        if (Interface() == "eth")
            throw new Issue("Activez le Wi-Fi de l’imprimante avant la recherche.", "ethernet");
        Send("do", "wifi_scan");
        var response = Collect(16000, scan: true);
        if (response.Length == 0)
            throw new Issue("L’imprimante n’a pas répondu à la recherche Wi-Fi.", "scan");
        HashSet<(string, string)> seen = [];
        List<ScanResult> networks = [];
        bool failed = false;
        foreach (var range in response.AsSpan().SplitAny("\r\n\0"u8))
        {
            string line = Decode(response.AsSpan(range));
            if (ScanFailure(line)) failed = true;
            if (ScanRow(line) is {} row && seen.Add((row.ssid, row.security))) networks.Add(row);
        }
        if (networks.Count == 0 && failed)
            throw new Issue("Le module Wi-Fi a refusé la recherche.", "module");
        return new { networks };
    }
}
