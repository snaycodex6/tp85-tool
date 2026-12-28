using System.Text;
using System.Text.Json;

namespace TP85;

internal record UsbDevice(string Id, string Pair, string Name, string Serial, string Session, string Path)
{
    public object PublicInfo => new { id = Id, pair = Pair, name = Name, serial = Serial, session = Session, printer = true };

    public static UsbDevice Select(IEnumerable<UsbDevice> devices, string id, string session)
    {
        var matches = devices.Where(d => id == "" || d.Id == id || d.Pair == id.ToLowerInvariant()).ToList();
        if (matches.Count == 0) throw new Issue("Imprimante USB absente. Vérifiez le câble et l’alimentation.", "absent");
        if (matches.Count != 1) throw new Issue("Plusieurs imprimantes sont branchées. Sélectionnez celle à configurer.", "multiple");
        if (session != "" && session != matches[0].Session)
            throw new Issue("L’imprimante a été rebranchée. Relisez son état avant de continuer.", "changed");
        return matches[0];
    }
}

internal record Reply(bool ok, object data, string log = "")
{
    public static Reply Failure(Issue error, IEnumerable<string>? lines = null) =>
        new(false, new { error = error.Message, code = error.Code }, string.Join('\n', (lines ?? []).Append(error.Message)));
}

// The same JSON contract is used by WebView2, the CLI and the cross-platform tests.
internal sealed class Service(Func<IReadOnlyList<UsbDevice>> devices, Func<UsbDevice, ITransport> openUsb,
                              Func<object> discover, Timing? timing = null,
                              Func<string, int, ITransport>? openTcp = null,
                              Func<string, string, string>? probe = null)
{
    public Reply Run(JsonElement request)
    {
        List<string> lines = [];
        try
        {
            if (request.ValueKind != JsonValueKind.Object) throw new Issue("Requête JSON invalide.");
            bool verbose = request.Flag("verbose");
            var data = Execute(request, line => { if (verbose) lines.Add(line); });
            return new(true, data, string.Join('\n', lines));
        }
        catch (Issue error) { return Reply.Failure(error, lines); }
        catch (Exception error) when (request.ValueKind == JsonValueKind.Object &&
            (request.Text("action") == "detect_usb" || request.Text("mode") == "usb"))
        {
            string stage = request.Text("action") == "detect_usb" ? "détection" : "communication";
            return Reply.Failure(Usb.Unexpected(stage, error), lines);
        }
        catch (Exception) { return Reply.Failure(new Issue("L’opération a échoué. Vérifiez la connexion.", "error"), lines); }
    }

    // Internal buzzer only. No external drawer pulse or arbitrary bytes.
    internal static byte[] ReceiptCommand(JsonElement body)
    {
        byte Parameter(string key, byte max = 255)
        {
            string text = body.Text(key);
            if (!byte.TryParse(text, out byte value) || value == 0 || value > max || value.ToString() != text)
                throw new Issue("Paramètre de signal sonore invalide.");
            return value;
        }
        return body.Text("setting") switch
        {
            "silent" => [0x1b, 0x65, 0],
            "beep" => [0x1b, 0x65, 1, 0x12, 0x28, 0x41, 5, 0, 0x61, 0x64,
                       Parameter("count"), Parameter("duration"), Parameter("interval")],
            "volume" => [0x12, 0x10, Parameter("level", 4)],
            _ => throw new Issue("Réglage d’impression inconnu.")
        };
    }

    private object Execute(JsonElement body, Action<string> log)
    {
        string action = body.Text("action");
        switch (action)
        {
            case "validate_wifi": case "validate_ap":
                Settings.Plan(body, action == "validate_ap");
                return new { valid = true };
            case "detect_usb":
                var list = devices().Select(d => d.PublicInfo).ToArray();
                return list.Length == 1 ? new { devices = list, printer = list[0] } : new { devices = list };
            case "discover": return discover();
            case "receipt_settings": case "wifi": case "ap": case "switch": case "wifi_default": case "raw_set": case "raw_do":
                if (!body.Flag("confirmed")) throw new Issue("Confirmez cette opération sur l’imprimante.", "confirmation");
                break;
            case "status": case "info": case "verify": case "identify": case "scan":
            case "network_port": case "test": case "config_page": case "raw_get": break;
            default: throw new Issue("Action inconnue.");
        }
        var plan = action is "wifi" or "ap" ? Settings.Plan(body, action == "ap") : null;
        string name = body.Text("name");
        if (action.StartsWith("raw_", StringComparison.Ordinal))
        {
            Settings.ValidateName(name);
            string[] sensitive = ["password", "passphrase", "pwd", "key", "secret", "psk", "token"];
            if (action == "raw_get" && sensitive.Any(word => name.Contains(word, StringComparison.OrdinalIgnoreCase)))
                throw new Issue("La lecture des mots de passe et des clés n’est pas disponible.");
            if (action == "raw_set") Settings.ValidateText(body.Text("value"), "La valeur");
        }
        UsbDevice? usb = null;
        string ip = body.Text("ip");
        int port = 9100;
        switch (body.Text("mode"))
        {
            case "usb":
                usb = UsbDevice.Select(devices(), body.Text("usb_id"), body.Text("session"));
                break;
            case "net":
                if (action == "switch") throw new Issue("Le changement d’interface nécessite une liaison USB.");
                if (!int.TryParse(body.Text("port", "9100"), out port) || port is < 1 or > 65535 ||
                    !(Settings.IPv4(ip) || ip == "127.0.0.1"))
                    throw new Issue("Adresse IPv4 ou port invalide.");
                break;
            default: throw new Issue("Choisissez une imprimante USB ou une adresse IP.");
        }

        if (action == "network_port" && (usb != null || body.Text("serial") != ""))
            throw new Issue("Choisissez une nouvelle adresse réseau.");
        var receipt = action == "receipt_settings" ? ReceiptCommand(body) : null;
        using var transport = usb != null ? openUsb(usb) : openTcp?.Invoke(ip, port) ?? new TcpTransport(ip, port);
        if (action == "network_port") return new { port_only = true, via = transport.Description };
        var printer = new Printer(transport, timing ?? Timing.SystemClock, log);
        printer.Drain();
        string serial = body.Text("serial");
        var mismatch = new Issue("Le numéro de série à cette adresse ne correspond pas à l’imprimante choisie.", "changed");
        // Compare ESC/POS IDs to one another, never to a truncated HPRT
        // serial. This independent check must never authorize writes.
        if (action == "identify")
        {
            string id = body.Text("escpos_serial");
            if (usb != null || (serial == "" && id == "")) throw new Issue("Numéro de série manquant.");
            if (id != "")
            {
                string actual = printer.EscposSerial();
                if (actual != "")
                {
                    if (actual != id) throw mismatch;
                    return new { matched = true, via = "escpos" };
                }
            }
        }
        if (usb == null && serial != "")
        {
            string response = printer.Get("serial_no").Trim();
            if (response != "" && response != serial) throw mismatch;
            if (response == "" && action != "identify")
                throw new Issue("Le numéro de série réseau est indisponible.", "changed");
            if (action == "identify" && response != "") return new { matched = true, via = "serial" };
        }
        if (receipt != null)
        {
            transport.Write(receipt);
            return new { acknowledged = false, message = "Commande envoyée sans confirmation. Vérifiez le prochain ticket coupé." };
        }
        switch (action)
        {
            case "identify":
                throw new Issue("L’adresse de l’imprimante répond sur le port d’impression, sans transmettre de numéro de série.", "unverified");
            case "status": case "info": case "verify":
                bool links = body.Flag("links");
                JsonElement? expected = null;
                if (action == "verify")
                {
                    if (!body.TryGetProperty("expected", out var fields)) throw new Issue("Réglages à contrôler incomplets.");
                    expected = fields;
                }
                var info = printer.Snapshot(usb, action == "info", expected, links);
                if (links && usb != null && (string)info["mode"] == "client" && PrinterLink.Local((string)info["ip"]) &&
                    (action != "verify" || info["verified"] is true))
                    info["wifi_link"] = (probe ?? PrinterLink.Probe)((string)info["ip"], (string)info["escpos_serial"]);
                return info;
            case "scan": return printer.Scan();
            case "switch": return printer.Switch(body.Text("target"));
            case "wifi": case "ap": return printer.Apply(plan!);
            case "test":
                var ticket = $"TP85 Tool - Test depuis Windows\n{DateTime.Now:dd/MM/yyyy HH:mm:ss}\n\n\n\n\n";
                transport.Write([0x1b, 64, 0x1b, 97, 1, .. Encoding.ASCII.GetBytes(ticket), 0x1d, 86, 66, 0]);
                return new { message = "Ticket de test envoyé." };
            case "config_page": case "wifi_default":
                bool reset = action == "wifi_default";
                string label = reset ? "Réinitialisation Wi-Fi" : "Page de configuration";
                // Firmware spelling. Only a disconnect after a complete write can indicate a restart.
                printer.Send("do", reset ? "wifi_default" : "configguration_page");
                string answer;
                try { answer = printer.Response(3000); }
                catch (Issue e) when (reset && e.Code is "absent" or "disconnected")
                {
                    return new { acknowledged = false, message = "Réinitialisation Wi-Fi demandée sans confirmation. Connexion interrompue, redémarrage possible." };
                }
                if (answer != "" && !Printer.Ok(answer)) throw new Issue($"{label} refusée par l’imprimante.", "refused");
                return new { acknowledged = answer != "",
                    message = answer == "" ? $"{label} demandée sans confirmation." : $"{label} demandée. Commande acceptée." };
            case "raw_get": return new { result = printer.Get(name) };
            case "raw_set":
                printer.Send("setval", name, body.Text("value"));
                if (!Printer.Ok(printer.Response())) throw new Issue("Écriture non confirmée.", "unconfirmed");
                return new { result = "OK" };
            case "raw_do":
                var reply = printer.Action(name, 3000);
                return new { result = reply == "" ? "Commande envoyée, sans réponse." : reply };
            default: throw new Issue("Action inconnue.");
        }
    }

    public int Command()
    {
        using var input = Console.OpenStandardInput();
        using var output = Console.OpenStandardOutput();
        byte[] bytes = new byte[32769];
        int size = input.ReadAtLeast(bytes, bytes.Length, throwOnEndOfStream: false);
        Reply reply;
        try
        {
            if (size >= bytes.Length) throw new JsonException();
            using var request = JsonDocument.Parse(bytes.AsMemory(0, size));
            reply = Run(request.RootElement);
        }
        catch (JsonException) { reply = Reply.Failure(new Issue("Requête JSON invalide.")); }
        JsonSerializer.Serialize(output, reply);
        output.WriteByte((byte)'\n');
        return reply.ok ? 0 : 1;
    }
}
