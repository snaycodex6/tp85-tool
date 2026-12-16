using System.Text;
using System.Text.Json;
using TP85;

// Stateful printer with a virtual clock. No system devices or network sockets.
internal sealed class Simulation : ITransport
{
    internal static readonly UsbDevice First = new("20d1:7009@4#0001", "20d1:7009", "TP85H", "TP85HV0001", "120", "");
    internal static readonly UsbDevice Other = new("20d1:7009@8#0002", "20d1:7009", "TP85H", "TP85HV0002", "101", "");
    internal Dictionary<string, string> Saved = new()
    {
        ["serial_no"] = "TP85HV00019", ["wifi_mac"] = "6C:C4:12:34:56:78", ["wifi_mode"] = "2",
        ["wifi_ap_name"] = "AP TP85", ["wifi_ap_ip"] = "192.168.1.1", ["wifi_ap_auth"] = "WPA/WPA2-PSK",
        ["wifi_ap_channel"] = "6", ["wifi_sta_name"] = "Old", ["wifi_sta_ip"] = "0.0.0.0",
        ["wifi_sta_auth"] = "OPEN", ["wifi_sta_encry"] = "", ["wifi_dhcp"] = "enable"
    };
    private Dictionary<string, string> staged;
    private readonly List<string> commands = [];
    private bool powered = true, multiple;
    private int lost, generation = 120;
    private string scan = "1\tCafe\tWPA2-PSK\tAES\t-41\r\n2\tCafe\tWPA2PSK\tAES\r3\tLibre\tOPEN\t-77\n4\t\tWEP\r\n";
    internal Dictionary<string, string> Answers = [];
    internal bool Disconnected, SilentAll;
    internal string Mode = "wifi", DisconnectOn = "";
    internal HashSet<string> Refuse = [], Ignore = [], Silent = [];
    internal readonly List<string> Writes = [];
    internal readonly Queue<byte[]> Replies = new();
    internal long Time;
    internal readonly Service Service;
    internal readonly Timing Clock;
    public string Description => "Simulation";

    public Simulation()
    {
        staged = new(Saved);
        Clock = new Timing(() => Time, delay => Time += delay);
        Service = new Service(Devices, _ => this,
            () => new { devices = new[] { new { name = "TP85H", ip = "192.168.10.82", port = 9100 } } }, Clock, (_, _) => this);
    }

    private IReadOnlyList<UsbDevice> Devices()
    {
        if (lost > 0) { lost--; return []; }
        if (!powered) return [];
        var device = First with { Session = generation.ToString() };
        return multiple ? [device, Other] : [device];
    }

    public byte[] Read(int milliseconds)
    {
        if (Disconnected) throw new Issue("Débranchée", "absent");
        Time += 2;
        return Replies.TryDequeue(out var packet) ? packet : [];
    }

    public void Write(byte[] bytes)
    {
        if (bytes.SequenceEqual(new byte[] { 0x10, 4, 1 }))
        {
            Writes.Add("status");
            if (!SilentAll && !Silent.Contains("status")) Replies.Enqueue([0x16]);
            return;
        }
        if (bytes.AsSpan().StartsWith("\u001b@"u8)) { Writes.Add("ticket"); return; }
        string line = Encoding.ASCII.GetString(bytes);
        if (!line.StartsWith("\u001b\u001c& V1 ", StringComparison.Ordinal) || !line.EndsWith("\r\n", StringComparison.Ordinal))
            throw new Exception("Trame HPRT incorrecte.");
        line = line[7..^2];
        Writes.Add(line);
        var parts = line.Split('"');
        string name = parts[1];
        if (SilentAll) return;
        if (DisconnectOn == name) { Disconnected = true; return; }
        bool get = parts[0] == "getval ", set = parts[0] == "setval ";
        string result = "OK";
        if (Refuse.Contains(name) || (set && Refuse.Contains("set_" + name))) result = "ERROR";
        else if (set) { if (!Ignore.Contains(name)) staged[name] = parts[3]; }
        else if (get) result = name == "switch_wifi_eth" ? Mode : staged.GetValueOrDefault(name, "");
        else if (name == "wifi_scan") result = scan;
        else if (name == "wifi_read_params") staged = new(Saved);
        else if (name == "wifi_update_params") Saved = new(staged);
        else if (name == "reset_printer") Mode = staged["switch_wifi_eth"];
        if (Silent.Contains(get ? "get_" + name : name)) return;
        if (!set) result = Answers.GetValueOrDefault(name, result);
        byte[] response = Encoding.UTF8.GetBytes(result.EndsWith("\r\n", StringComparison.Ordinal) ? result : result + '\0');
        int split = Math.Min(4, response.Length);
        Replies.Enqueue([]);
        Replies.Enqueue(response[..split]);
        Replies.Enqueue([]);
        Replies.Enqueue(response[split..]);
    }

    public void Dispose() { }

    internal void Simulate()
    {
        Mode = "eth";
        while (Console.ReadLine() is { } line)
        {
            using var json = JsonDocument.Parse(line);
            var request = json.RootElement;
            string action = request.Text("action");
            Reply reply;
            if (action == "_fixture")
            {
                if (request.TryGetProperty("power", out var power)) powered = power.GetBoolean();
                if (request.TryGetProperty("multi", out var multi)) multiple = multi.GetBoolean();
                Mode = request.Text("mode", Mode);
                scan = request.Text("scan", scan);
                if (request.TryGetProperty("ignore", out var ignore)) Ignore = ignore.Deserialize<HashSet<string>>()!;
                if (request.TryGetProperty("refuse", out var refuse)) Refuse = refuse.Deserialize<HashSet<string>>()!;
                Saved["wifi_sta_ip"] = request.Text("ip", Saved["wifi_sta_ip"]);
                Saved["wifi_sta_name"] = request.Text("ssid", Saved["wifi_sta_name"]);
                reply = new(true, new { commands });
            }
            else if (action is "copy" or "writing") reply = new(true, new { });
            else
            {
                if (action != "detect_usb") commands.Add(action);
                reply = Service.Run(request);
                if (JsonSerializer.SerializeToElement(reply.data).Flag("pending")) { generation++; lost = 1; }
            }
            Console.WriteLine(JsonSerializer.Serialize(reply));
        }
    }
}
