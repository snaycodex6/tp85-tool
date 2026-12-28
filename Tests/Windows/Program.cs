using System.Text.Json;
using TP85;

if (args is ["--request"])
    return new Service(() => [], _ => throw new Issue("Simulation uniquement."), () => new { }).Command();
if (args is ["--simulate"])
{
    new Simulation().Simulate();
    return 0;
}

const string secret = "test-only-4455";
int count = 0;
void Check(bool ok)
{
    if (!ok) throw new Exception("Échec du contrôle.");
}
void Test(string title, Action<Simulation> test)
{
    try { test(new Simulation()); }
    catch (Exception error) { throw new Exception(title, error); }
    count++;
    Console.WriteLine($"✓ {title}");
}

JsonElement Call(Simulation mock, string action, object? extra = null, string? error = null)
{
    Dictionary<string, object> request = new()
    {
        ["action"] = action, ["mode"] = "usb", ["usb_id"] = Simulation.First.Id,
        ["session"] = "120", ["ssid"] = "  Boutique  ", ["password"] = secret,
        ["confirmed"] = true, ["verbose"] = true
    };
    if (extra != null)
        foreach (var field in JsonSerializer.SerializeToElement(extra).EnumerateObject()) request[field.Name] = field.Value;
    var reply = mock.Service.Run(JsonSerializer.SerializeToElement(request));
    var data = JsonSerializer.SerializeToElement(reply.data);
    Check(!JsonSerializer.Serialize(reply).Contains(secret));
    if (reply.ok != (error == null) || (error != null && data.Text("code") != error))
        throw new Exception($"Résultat inattendu pour {action} ({data.Text("code")}).");
    return data;
}

Test("Réponses fragmentées et lecture sans secrets", m =>
{
    var status = Call(m, "info");
    Check(status.Text("mode") == "ap" && status.Text("ssid") == "AP TP85" && status.Text("ip") == "192.168.1.1");
    Check(!m.Writes.Any(s => s.Contains("password")));
});
Test("Absence de réponse et délais bornés", m =>
{
    m.SilentAll = true;
    Call(m, "status", error: "timeout");
    Check(m.Time <= 15000);
});
Test("Lecture sans accusé ESC/POS", m =>
{
    m.Silent.Add("status");
    var status = Call(m, "status");
    Check(status.Flag("alive") && !status.GetProperty("escpos_responsive").GetBoolean());
});
Test("Interface et module Wi-Fi normalisés sans toucher au SSID", m =>
{
    m.Mode = " eth \r\n";
    Call(m, "wifi", error: "ethernet");
    Check(!m.Writes.Any(w => w.StartsWith("setval")));
    m.Mode = " wifi ";
    m.Silent = ["wifi_read_params", "wifi_sta_name", "wifi_dhcp"];
    m.Answers = new() { ["wifi_mac"] = " 6C:C4:12:34:56:78 ", ["wifi_mode"] = " 2\r\n", ["wifi_dhcp"] = " enable " };
    var expected = Call(m, "wifi").GetProperty("expected");
    Check(expected.Text("switch_wifi_eth") == "wifi" && m.Saved["wifi_sta_name"] == "  Boutique  ");
});
Test("Canal AP sans accusé, valeur indisponible ou refus", _ =>
{
    foreach (string reply in new[] { "", "-", "?", " ", "ERROR", " FAIL ", "NG", "OK" })
    {
        var m = new Simulation();
        m.Silent.Add("wifi_ap_channel");
        m.Answers["wifi_ap_channel"] = reply;
        bool accepted = reply is "" or "-" or "?" or " ";
        Call(m, "ap", error: accepted ? null : "unconfirmed");
        Check(m.Writes.Contains("do \"wifi_update_params\"") == accepted);
    }
});
Test("Bip interne, volume, refus et identité réseau", m =>
{
    Call(m, "receipt_settings", new { setting = "silent", confirmed = false }, "confirmation");
    foreach (string count in new[] { "0", "256", "-1", "3.5" })
        Call(m, "receipt_settings", new { setting = "beep", count, duration = 1, interval = 1 }, "invalid");
    Call(m, "receipt_settings", new { setting = "volume", level = 5 }, "invalid");
    Call(m, "receipt_settings", new { mode = "net", ip = "192.168.10.32", serial = "OTHER", setting = "silent" }, "changed");
    Check(m.Buzzer.Count == 0);
    var result = Call(m, "receipt_settings", new { setting = "beep", count = 2, duration = 3, interval = 4 });
    Check(!result.GetProperty("acknowledged").GetBoolean());
    Call(m, "receipt_settings", new { setting = "silent" });
    Call(m, "receipt_settings", new { setting = "volume", level = 3 });
    Check(m.Buzzer.Count == 3 && m.Buzzer[0].SequenceEqual(new byte[] {27,101,1,18,40,65,5,0,97,100,2,3,4}) &&
        m.Buzzer[1].SequenceEqual(new byte[] {27,101,0}) && m.Buzzer[2].SequenceEqual(new byte[] {18,16,3}));
});
Test("Ethernet au branchement même si le module Wi-Fi refuse la lecture", m =>
{
    Check(Call(m, "status").Text("eth_ip") == "" && !m.Writes.Any(w => w.Contains("eth_ip")));
    m.Mode = "eth";
    m.Refuse.Add("wifi_read_params");
    var wired = Call(m, "status");
    foreach (string key in new[] { "eth_ip", "eth_dhcp", "eth_gateway", "eth_mask", "eth_mac" })
        Check(wired.Text(key) == m.Saved[key]);
    m.Answers = new() { ["eth_ip"] = "0.0.0.0", ["eth_gateway"] = "ERROR", ["eth_mac"] = "??" };
    var refreshed = Call(m, "status");
    Check(refreshed.Text("eth_ip") == "" && refreshed.Text("eth_gateway") == "" && refreshed.Text("eth_mac") == "");
});
Test("Détection sans champ mode et sans divulgation du détail de l’exception", _ =>
{
    var service = new Service(() => throw new InvalidOperationException(secret), d => throw new Exception(), () => new {});
    var reply = service.Run(JsonSerializer.SerializeToElement(new { action = "detect_usb" }));
    Check(!reply.ok && reply.log.Contains("détection") && !reply.log.Contains(secret));
});
Test("Ethernet bloque la recherche et les écritures Wi-Fi", m =>
{
    m.Mode = "eth";
    Check(Call(m, "status").Text("ip") == "");
    Call(m, "wifi", error: "ethernet");
    Call(m, "scan", error: "ethernet");
    Check(!m.Writes.Any(w => w.StartsWith("setval")));
});
Test("Une seule bascule et un seul redémarrage", m =>
{
    m.Mode = "eth";
    Check(Call(m, "switch", new { target = "wifi" }).Flag("pending"));
    Check(!Call(m, "switch", new { target = "wifi" }).Flag("pending"));
    Check(m.Writes.Count(w => w == "do \"reset_printer\"") == 1);
});
Test("Refus de bascule sans redémarrage", m =>
{
    m.Refuse.Add("set_switch_wifi_eth");
    Call(m, "switch", new { target = "eth" }, "refused");
    Check(m.Writes.Count == 2);
});
Test("Aucune commande sur imprimante absente, ambiguë ou rebranchée", m =>
{
    Call(m, "wifi", new { usb_id = "ffff:ffff" }, "absent");
    Call(m, "wifi", new { session = "32" }, "changed");
    try { UsbDevice.Select([Simulation.First, Simulation.Other], "20d1:7009", ""); throw new Exception(); }
    catch (Issue e) when (e.Code == "multiple") { }
    Check(UsbDevice.Select([Simulation.First, Simulation.Other], Simulation.Other.Id, "").Serial.EndsWith("0002"));
    Check(m.Writes.Count == 0);
});
Test("Recherche avec doublons et SSID masqué", m =>
{
    var rows = Call(m, "scan").GetProperty("networks");
    Check(rows.GetArrayLength() == 2 && rows[0].Text("security") == "WPA2PSK" && rows[1].Text("ssid") == "Libre");
});
Test("Enregistrement, relecture et confidentialité", m =>
{
    var receipt = Call(m, "wifi");
    Check(receipt.Flag("acknowledged") && receipt.Flag("pending"));
    Check(m.Saved["wifi_sta_password"] == secret && m.Saved["wifi_sta_name"] == "  Boutique  ");
    Check(Call(m, "verify", receipt).Flag("verified"));
    Check(!m.Writes.Contains("getval \"wifi_sta_password\""));
    Check(m.Writes.Count(w => w == "do \"wifi_update_params\"") == 1);
});
Test("TP85H, chiffrement WPA2 explicitement vide, refusé ou différent", m =>
{
    var receipt = Call(m, "wifi");
    var proof = new { expected = receipt.GetProperty("expected"), links = true };
    m.Saved["wifi_sta_encry"] = "";
    m.Saved["wifi_sta_ip"] = "192.168.10.81";
    m.Saved["bt_name"] = "Caisse";
    m.WifiLink = "connected";
    var result = Call(m, "verify", proof);
    Check(result.Flag("verified") && result.Flag("cipher_unreported") && result.Text("wifi_link") == "connected");
    Check(result.GetProperty("raw").Text("bt_name") == "Caisse");
    foreach (string value in new[] { "ERROR", "TKIP", "-", "FAIL" })
    {
        m.Saved["wifi_sta_encry"] = value;
        var bad = Call(m, "verify", proof);
        Check(!bad.Flag("verified") && !bad.Flag("cipher_unreported"));
    }
    Check(m.Writes.Count(s => s == "do \"wifi_update_params\"") == 1);
});
Test("Identité réseau, numéros ESC/POS indépendants du numéro HPRT", m =>
{
    m.Saved["wifi_mode"] = "1";
    m.Saved["wifi_sta_ip"] = "192.168.10.81";
    var usb = Call(m, "status", new { links = true });
    Check(usb.Text("escpos_serial") == m.EscposId && usb.Text("serial") != m.EscposId);
    var target = new { mode = "net", ip = "192.168.10.81", serial = m.Saved["serial_no"], escpos_serial = usb.Text("escpos_serial") };
    m.Answers["serial_no"] = "";
    Check(Call(m, "identify", target).Text("via") == "escpos");
    Call(m, "wifi", target, "changed");
    m.EscposId += "0";
    Call(m, "identify", target, "changed");
    m.Silent.Add("serial_id");
    Call(m, "identify", target, "unverified");
    m.Answers["serial_no"] = target.serial;
    Check(Call(m, "identify", target).Text("via") == "serial");
    m.Answers["serial_no"] = "Autre";
    Call(m, "identify", target, "changed");
    Check(!m.Writes.Any(s => s.StartsWith("setval", StringComparison.Ordinal)));
    Check(new[] { target.ip, "10.1.1.5", "172.16.0.10", "172.31.12.3" }.All(PrinterLink.Local));
    Check(!new[] { "127.0.0.1", "172.32.0.10", "1.1.1.1", "10.0.0.1\n" }.Any(PrinterLink.Local));
});
Test("Ancien SSID, lecture manquante ou retour Ethernet sans validation", m =>
{
    var receipt = Call(m, "wifi");
    m.Saved["wifi_sta_name"] = "  boutique  ";
    Check(!Call(m, "verify", receipt).Flag("verified"));
    m.Saved["wifi_sta_name"] = "  Boutique  ";
    m.Silent.Add("get_wifi_sta_encry");
    Check(!Call(m, "verify", receipt).Flag("verified"));
    m.Silent.Clear();
    m.Mode = "eth";
    Check(!Call(m, "verify", receipt).Flag("verified"));
});
Test("Refus des paramètres et clé sans accusé", m =>
{
    foreach (string field in new[] { "wifi_mode", "wifi_sta_name", "wifi_dhcp", "wifi_sta_auth", "wifi_sta_encry", "wifi_sta_password" })
    {
        m.Refuse = [field];
        Call(m, "wifi", error: "refused");
    }
    m.Refuse.Clear();
    m.Silent.Add("wifi_sta_password");
    Call(m, "wifi", error: "unconfirmed");
    Check(!m.Writes.Any(w => w.Contains("wifi_update_params") || w.Contains("getval \"wifi_sta_password\"")));
});
Test("Écriture sans accusé comparée avant validation", m =>
{
    m.Silent.Add("wifi_sta_name");
    m.Ignore.Add("wifi_sta_name");
    Call(m, "wifi", error: "unconfirmed");
    Check(m.Writes.Contains("getval \"wifi_sta_name\""));
    m.Ignore.Clear();
    Call(m, "wifi");
});
Test("Refus ou déconnexion après la dernière commande", m =>
{
    m.Refuse.Add("wifi_update_params");
    Call(m, "wifi", error: "refused");
    m.DisconnectOn = "wifi_update_params";
    var result = Call(m, "wifi");
    Check(result.Flag("pending") && !result.Flag("acknowledged"));
});
Test("Déconnexion avant validation", m =>
{
    m.DisconnectOn = "wifi_sta_auth";
    Call(m, "wifi", error: "absent");
    Check(!m.Writes.Contains("do \"wifi_update_params\""));
});
Test("Rejet des entrées invalides avant connexion", m =>
{
    foreach (var invalid in new object[] {
        new { ssid = " " }, new { ssid = "Réseau" }, new { ssid = "x\ny" }, new { ssid = new string('a', 33) },
        new { password = "short" }, new { password = "bad\"value" }, new { password = new string('g', 64) },
        new { auth = "WPA3" }, new { auth = "SHARED", password = "12345", wep_keyid = 5 }, new { encry = "NONE" },
        new { static_ip = "10.0.0.1" }, new { static_ip = "10.0.0.1", gateway = "10.0.0.2" },
        new { static_ip = "10.0.0.1", netmask = "255.255.255.0" },
        new { static_ip = "0.0.0.0" }, new { static_ip = "123.4" }, new { static_ip = "10.0.0.1", gateway = "11.0.0.2", netmask = "255.0.0.0" },
        new { static_ip = "10.0.0.1", gateway = "10.0.0.2", netmask = "255.255.0.255" }
    }) Call(m, "wifi", invalid, "invalid");
    Check(m.Writes.Count == 0 && m.Time == 0);
});
Test("Réseau ouvert, clé WEP et clé hexadécimale", m =>
{
    var open = Call(m, "wifi", new { auth = "OPEN" });
    Check(!m.Writes.Any(w => w.Contains("password")));
    m.Saved["wifi_sta_encry"] = "";
    Check(Call(m, "verify", open).Flag("verified"));
    var wep = Call(m, "wifi", new { auth = "SHARED", password = "ABCDE", wep_keyid = 2 });
    Check(Call(m, "verify", wep).Flag("verified"));
    Call(m, "wifi", new { password = new string('e', 64) });
});
Test("IP fixe, masque et passerelle", m =>
{
    var r = Call(m, "wifi", new { static_ip = " 192.168.2.44\r\n", netmask = " 255.255.255.0\r\n", gateway = " 192.168.2.1\r\n" });
    Check(m.Saved["wifi_dhcp"] == "disable" && m.Saved["wifi_sta_ip"] == "192.168.2.44"
        && m.Saved["wifi_gatew"] == "192.168.2.1" && m.Saved["wifi_netmask"] == "255.255.255.0");
    Check(Call(m, "verify", r).Flag("verified"));
    Call(m, "wifi", new { static_ip = " \r\n" });
    Check(m.Saved["wifi_dhcp"] == "enable");
});
Test("Point d’accès et contrôle du canal", m =>
{
    Call(m, "ap", new { channel = "0" }, "invalid");
    var r = Call(m, "ap", new { channel = 11, ip_ap = "192.168.5.1" });
    Check(Call(m, "verify", r).Flag("verified"));
});
Test("Confirmation obligatoire et commandes encadrées", m =>
{
    foreach (string action in new[] { "ap", "wifi", "switch", "raw_set", "raw_do", "wifi_default" })
        Call(m, action, new { confirmed = false }, "confirmation");
    foreach (var name in new[] { "", "wifi_sta_password", "wifi_ap_password", "test\r\n", "model\"" })
        Call(m, "raw_get", new { name }, "invalid");
    Call(m, "raw_set", new { name = "test", value = "abc\r\n" }, "invalid");
    Check(m.Writes.Count == 0);
});
Test("Identité du périphérique réseau avant écriture", m =>
{
    Call(m, "wifi", new { mode = "net", ip = "10.0.0.2", serial = "another" }, "changed");
    Check(!m.Writes.Any(w => w.StartsWith("setval")));
    Check(Call(m, "identify", new { mode = "net", ip = "10.0.0.2", serial = m.Saved["serial_no"] }).Flag("matched"));
});
Test("Ticket et page de configuration séparés des réglages", m =>
{
    Call(m, "test");
    Call(m, "config_page");
    Check(m.Writes.SequenceEqual(["ticket", "do \"configguration_page\""]));
});
Test("Adresses, validation des accusés et délai continu", m =>
{
    Check(!Settings.MacAddress("01:23-45:67:89:AB") && !Settings.MacAddress("0123456789AB:") && !Settings.MacAddress("０１２３４５６７８９ＡＢ"));
    Check(Settings.MacAddress("0123456789ab") && Settings.MacAddress("01-23-45-67-89-ab"));
    Check(!Settings.MacAddress("00-00-00-00-00-00") && Settings.MacAddress("01:23:45:67:89:AB"));
    Check(!Settings.IPv4("127.0.0.1") && !Settings.IPv4("255.0.0.1") && !Settings.IPv4("012.3.4.5"));
    Check(Printer.Ok("OK\0OK\r\n") && !Printer.Ok("OK\0ERROR") && !Printer.Ok(""));
    for (int i = 0; i < 500; i++) m.Replies.Enqueue([1]);
    Call(m, "status", error: "busy");
});
Test("Limite de taille des réponses", m =>
{
    var printer = new Printer(m, m.Clock, _ => { });
    m.Replies.Enqueue(new byte[131073]);
    try { printer.Response(); throw new Exception(); }
    catch (Issue e) when (e.Code == "protocol") { }
});
Test("Absence de module Wi-Fi", m =>
{
    m.Mode = "";
    m.Saved["wifi_mac"] = "00:00:00:00:00:00";
    m.Saved["wifi_mode"] = "";
    Check(!Call(m, "status").Flag("wifi_module"));
    Call(m, "wifi", error: "module");
    Check(!m.Writes.Any(w => w.StartsWith("setval")));
});
Test("Redémarrage après bascule refusé, silencieux ou interrompu", _ =>
{
    foreach (string reply in new[] { "ERROR", "NG", "", "disconnect" })
    {
        var m = new Simulation();
        if (reply == "disconnect") m.DisconnectOn = "reset_printer";
        else m.Answers["reset_printer"] = reply;
        bool refused = reply is "ERROR" or "NG";
        var result = Call(m, "switch", new { target = "eth" }, refused ? "refused" : null);
        if (!refused) Check(result.Flag("pending"));
        Check(m.Writes.Count(w => w == "do \"reset_printer\"") == 1);
    }
});
Test("Accusé des commandes de configuration sans nouvel envoi", _ =>
{
    foreach (var (action, name) in new[] { ("config_page", "configguration_page"), ("wifi_default", "wifi_default") })
    {
        foreach (string reply in new[] { "ERROR", "FAIL", "NG", "OK", "" })
        {
            var m = new Simulation();
            if (reply == "") m.Silent.Add(name);
            else m.Answers[name] = reply;
            bool refused = reply is not ("" or "OK");
            var result = Call(m, action, error: refused ? "refused" : null);
            if (!refused) Check(result.GetProperty("acknowledged").GetBoolean() == (reply == "OK"));
            if (reply == "") Check(result.Text("message").Contains("sans confirmation"));
            Check(m.Writes.SequenceEqual([$"do \"{name}\""]) && m.Replies.All(bytes => bytes.Length == 0));
        }
        var restart = new Simulation { DisconnectOn = name };
        if (action == "wifi_default")
        {
            var result = Call(restart, action);
            Check(!result.Flag("acknowledged") && result.Text("message").Contains("redémarrage"));
        }
        else Call(restart, action, error: "absent");
        Check(restart.Writes.Count == 1);
    }
});
Test("Échec du rendu pendant la confirmation de fermeture", _ =>
{
    var state = new WindowState();
    List<string> events = [];
    void Report(string message)
    {
        Check(state.ConfirmingClose);
        Check(!state.AllowClose(false, () => throw new Exception("Fermeture imbriquée.")));
        events.Add(message);
    }
    Check(!state.AllowClose(true, () => false));
    Check(events.Count == 0 && !state.Failed);
    Check(state.AllowClose(true, () =>
    {
        events.Add("confirmation");
        Check(!state.Fail("première panne", null, Report));
        Check(!state.Fail("autre panne", null, Report));
        Check(!state.AllowClose(false, () => throw new Exception("Dialogue imbriqué.")));
        events.Add("non");
        return false;
    }));
    Check(state.Failed && !state.ConfirmingClose);
    Check(state.AllowClose(true, () => throw new Exception("Deuxième dialogue.")));
    Check(events.SequenceEqual(["confirmation", "non", "première panne"]));
});
Test("Panne en mode de contrôle pendant une confirmation, diagnostic immédiat", _ =>
{
    var state = new WindowState();
    using var stderr = new StringWriter();
    void NoDialog(string _) => throw new Exception("Dialogue en mode de contrôle.");
    Check(state.AllowClose(true, () =>
    {
        Check(!state.Fail("panne", stderr, NoDialog));
        Check(stderr.ToString() == "panne" + Environment.NewLine);
        return false;
    }));
    Check(stderr.ToString() == "panne" + Environment.NewLine);
});
Test("Fenêtre et taille minimale bornées au bureau, bordures et DPI compris", _ =>
{
    foreach (var (width, height) in new[] { (1366, 768), (1920, 1080) })
    foreach (int percent in new[] { 100, 125, 150, 175, 200 })
    {
        int Pixels(int value) => value * percent / 100;
        System.Drawing.Size Outer(int w, int h) => new(Pixels(w) + Pixels(16), Pixels(h) + Pixels(39));
        var area = new System.Drawing.Rectangle(-width, 12, width, height - Pixels(48));
        var desired = Outer(990, 670);
        var minimum = Outer(790, 555);
        var (bounds, min) = WindowState.Fit(area, desired, minimum);
        Check(area.Contains(bounds) && bounds.Width == Math.Min(area.Width, desired.Width) &&
              bounds.Height == Math.Min(area.Height, desired.Height));
        Check(min.Width == Math.Min(bounds.Width, minimum.Width) && min.Height == Math.Min(bounds.Height, minimum.Height));
        Check(Math.Abs((bounds.Left - area.Left) - (area.Right - bounds.Right)) <= 1 &&
              Math.Abs((bounds.Top - area.Top) - (area.Bottom - bounds.Bottom)) <= 1);
    }
});
Test("Partage annulé en attente et navigation pendant la lecture de Source", _ =>
{
    var state = new WindowState();
    var queue = new SemaphoreSlim(0, 1);
    bool active = true;
    Task<Reply> Unexpected() => throw new Exception("Opération périmée exécutée.");
    var pending = state.ShareAsync(queue, () => active, Unexpected);
    Check(state.SharePending && !pending.IsCompleted);
    active = false;
    queue.Release();
    Check(pending.GetAwaiter().GetResult() == null && !state.SharePending && queue.CurrentCount == 1);
    queue.Dispose();
    try { state.ShareAsync(queue, () => true, Unexpected).GetAwaiter().GetResult(); throw new Exception("File active."); }
    catch (ObjectDisposedException) { Check(!state.SharePending); }
    active = true;
    Check(!WindowState.StillLocal(() => active, () => { active = false; return true; }));
});
Test("Une seule page locale active avant la fin du chargement", _ =>
{
    var offline = new LocalDocument(1, true, () => throw new Exception("Wi-Fi en mode de contrôle."));
    offline.ContentLoading(1);
    Check(offline.Loaded && offline.Wifi == null);
    var s = new Sharing();
    var next = new LocalDocument(2, false, () => s.Document.Wifi!);
    next.ContentLoading(1);
    Check(!next.Loaded);
    next.ContentLoading(2);
    Check(next.Loaded && next.Wifi != null && s.Queries == 0);
    s.Call(false);
    s.OnPrompt = () => s.Current = next;
    s.Call(true, "cancelled");
    Check(s.Reads == 0 && s.Printer.Writes.Count == 0);
});
Test("Partage réservé à la fenêtre et à une session USB exacte", m =>
{
    foreach (string action in new[] { "computer_wifi_preview", "computer_wifi_apply", "computer_wifi_networks" })
        Call(m, action, error: "invalid");
    var s = new Sharing();
    s.Call(false, "changed", new { mode = "net" });
    s.Call(false, "changed", new { session = "" });
    s.Call(false, "changed", new { usb_id = Simulation.First.Pair });
    s.Call(false, "cancelled", new { ip = "127.0.0.1" });
    s.Call(true, "changed");
    Check(s.Queries == 0 && s.Reads == 0 && m.Writes.Count == 0);
});
Test("Recherche Windows sans profil ni clé, limitée à la fenêtre et au branchement initial", _ =>
{
    var s = new Sharing();
    s.Call(false);
    s.Call(false, "cancelled", new { action = "computer_wifi_networks", ssid = "Interdit" });
    s.Call(false, "changed", new { action = "computer_wifi_networks", session = "autre" });
    var rows = s.Call(false, extra: new { action = "computer_wifi_networks" }).GetProperty("networks");
    Check(rows[0].Text("ssid") == "Local");
    s.Call(true, "changed");
    Check(s.Scans == 1 && s.Queries == 1 && s.Reads == 0 && s.Prompts == 0 && s.Opens == 0);
});
Test("Liste Windows simulée : réseaux visibles, dédoublonnés et compatibles", _ =>
{
    Check(System.Runtime.InteropServices.Marshal.SizeOf<WindowsWifi.AvailableNetwork>() == 628);
    WindowsWifi.AvailableNetwork Entry(string name, int auth, int cipher, int quality = 20)
    {
        var ssid = System.Text.Encoding.UTF8.GetBytes(name);
        return new WindowsWifi.AvailableNetwork {
            Profile = "Profil privé", Length = (uint)ssid.Length, Ssid = ssid, BssType = 1, BssidCount = 1,
            Quality = quality, Secure = auth == 1 ? 0 : 1, Authentication = auth, Cipher = cipher
        };
    }
    var result = JsonSerializer.SerializeToElement(WindowsWifi.Suggestions([
        Entry("Libre", 1, 0), Entry(" Cafe ", 7, 4, 90), Entry(" Cafe ", 7, 4, 80),
        Entry("WPA3", 9, 4), Entry("Entreprise", 6, 4), Entry("", 7, 4), Entry("Café", 7, 4),
        Entry("Absent", 7, 4) with { BssidCount = 0 }, Entry("Ad hoc", 1, 0) with { BssType = 2 }
    ]));
    var rows = result.GetProperty("networks");
    Check(rows.GetArrayLength() == 2 && rows[0].Text("ssid") == " Cafe " && rows[0].Text("security") == "WPA2PSK");
    Check(rows[1].Text("security") == "OPEN" && !result.ToString().Contains("Profil"));
});
Test("Profil WPA3 personnel Windows avec transition WPA2 explicite, puis validation et envoi", _ =>
{
    const string mode = """<transitionMode xmlns="http://www.microsoft.com/networking/WLAN/profile/v4">true</transitionMode>""";
    string xml = Sharing.ProfileXml("<protected>false</protected>", Sharing.Personal.Profile, "204361666520")
        .Replace("WPA2PSK", "WPA3SAE").Replace("</authEncryption>", mode + "</authEncryption>");
    string Parse(string value, ActiveWifi network, bool key = true) =>
        WindowsWifi.ParseKey(System.Text.Encoding.Unicode.GetBytes(value), network, key);
    var wifi = ActiveWifi.FromConnection(Guid.Empty, Sharing.Personal.Profile, " Cafe "u8, true, false, 9, 4, candidate =>
        Parse(xml.Replace("<protected>false", "<protected>true"), candidate, false) == "");
    Check(wifi.Transition && wifi.Auth == "WPA2PSK" && wifi.Cipher == "AES" && Parse(xml, wifi) == Sharing.Sentinel);
    var s = new Sharing { Network = wifi, OnRead = () => Parse(xml, wifi) };
    Check(s.Call(false).Text("auth") == "WPA2PSK" && s.Reads == 0);
    Check(s.Call(true).Flag("pending") && s.Prompts == 1 && s.Reads == 1);
    Check(s.Printer.Saved["wifi_sta_auth"] == "WPA2PSK" && s.Printer.Saved["wifi_sta_encry"] == "AES");
    foreach (string invalid in new[] { xml.Replace(mode, ""), xml.Replace(mode, mode + mode),
        xml.Replace(mode, mode.Replace("true", "false")), xml.Replace("/v4", "/v1"),
        xml.Replace("WPA3SAE", "WPA2PSK"), xml.Replace("AES", "TKIP"),
        xml.Replace("<useOneX>false", "<useOneX>true"), xml.Replace("204361666520", "00") })
    {
        foreach (bool key in new[] { false, true })
        {
            try { Parse(invalid, wifi, key); throw new Exception("Transition non confirmée acceptée."); }
            catch (Issue error) when (error.Code == "wifi_key") { }
        }
    }
    try { Parse(xml.Replace("<protected>false", "<protected>true"), wifi); throw new Exception("Clé chiffrée acceptée."); }
    catch (Issue error) when (error.Code == "wifi_key") { }
});
Test("WPA3 seul : suggestion sans profil réutilisable ni transmission", _ =>
{
    var s = new Sharing();
    s.Call(false);
    s.OnQuery = () => ActiveWifi.FromConnection(Guid.Empty, Sharing.Personal.Profile, " Cafe "u8, true, false, 9, 4, _ => false);
    var suggestion = s.Call(false);
    Check(suggestion.Text("ssid") == " Cafe " && suggestion.Text("manual").Contains("WPA3") &&
        !suggestion.TryGetProperty("auth", out var _));
    s.Call(true, "changed");
    Check(s.Prompts == 0 && s.Reads == 0 && s.Opens == 0 && s.Printer.Writes.Count == 0);
});
Test("Un aperçu Wi-Fi ne survit pas au remplacement du branchement USB", _ =>
{
    var initial = Simulation.First with { Path = @"\\?\USB#MI_00" };
    foreach (var replacement in new[] { initial with { Session = "121" }, initial with { Path = @"\\?\USB#MI_01" } })
    {
        var s = new Sharing { Device = initial };
        s.Call(false);
        s.Device = replacement;
        s.Call(true, "changed");
        s.Device = initial;
        s.Call(true, "changed"); // A rejected request consumed the preview.
        Check(s.Queries == 1 && s.Prompts == 0 && s.Reads == 0 && s.Opens == 0 && s.Printer.Writes.Count == 0);
        s.Device = replacement;
        s.Call(false);
        s.Device = replacement with { Path = replacement.Path.ToLowerInvariant() };
        Check(s.Call(true).Flag("pending") && s.Prompts == 1 && s.Reads == 1 && s.Opens == 1);
    }
    var missing = new Sharing { Device = initial with { Session = "" } };
    missing.Call(false, "changed");
    missing.Device = initial;
    missing.Call(true, "changed");
    Check(missing.Queries == 0 && missing.Prompts == 0 && missing.Reads == 0 && missing.Opens == 0);
});
Test("Partage WPA2 sur DHCP et vérification sans nouvel envoi", _ =>
{
    var s = new Sharing();
    var preview = s.Call(false);
    Check(preview.Text("ssid") == " Cafe " && s.Prompts == 0 && s.Reads == 0 && s.Printer.Writes.Count == 0);
    var result = s.Call(true);
    Check(s.Reads == 1 && s.Prompts == 1 && result.Flag("pending") && s.Guard.SequenceEqual([true, false]));
    Check(s.Printer.Saved["wifi_dhcp"] == "enable" && s.Printer.Saved["wifi_sta_password"] == Sharing.Sentinel);
    Check(Call(s.Printer, "verify", result).Flag("verified"));
    s.Call(true, "changed");
    Check(s.Printer.Writes.Count(w => w.Contains("wifi_sta_password")) == 1);
});
Test("Partage ouvert sans lecture de clé et filtre WPA personnel", _ =>
{
    var s = new Sharing { Network = ActiveWifi.FromConnection(Guid.Empty, "Cafe", "Cafe"u8, false, false, 1, 0) };
    s.Call(false);
    s.Call(true);
    Check(s.Prompts == 1 && s.Reads == 0 && !s.Printer.Writes.Any(w => w.Contains("password")));
    Check(ActiveWifi.FromConnection(Guid.Empty, "Cafe", "Cafe"u8, true, false, 4, 2).Cipher == "TKIP");
    foreach (var (name, enterprise, auth, cipher) in new[] {
        ("Cafe", false, 9, 4), ("Cafe", true, 7, 4), ("Cafe", false, 1, 1), ("Cafe", false, 6, 4),
        ("Café", false, 7, 4), (new string('a', 33), false, 7, 4), (" ", false, 7, 4) })
    {
        try
        {
            ActiveWifi.FromConnection(Guid.Empty, "Cafe", System.Text.Encoding.UTF8.GetBytes(name), true, enterprise, auth, cipher);
            throw new Exception("Connexion incompatible acceptée.");
        }
        catch (Issue error) when (error.Code == "computer_wifi") { }
    }
});
Test("Fenêtre indisponible ou contrôle tardif après confirmation", _ =>
{
    var s = new Sharing();
    s.Call(false);
    s.OnPrompt = () => s.OnAvailable = () => s.Printer.Time += 45000;
    s.Call(true, "cancelled");
    Check(s.Prompts == 1 && s.Reads == 0 && s.Guard.Count == 0);
    s.OnAvailable = null;
    s.Call(false);
    s.OnPrompt = null;
    s.OnRead = () => s.OnAvailable = () => s.Printer.Time += 60000;
    s.Call(true, "cancelled");
    Check(s.Reads == 1 && s.Printer.Writes.Count == 0 && s.Guard.Count == 0);
});
Test("Annulation, changement de profil ou de session avant la clé", _ =>
{
    var s = new Sharing { Accept = false };
    s.Call(false);
    s.Call(true, "cancelled");
    s.Accept = true;
    s.Call(false);
    s.Call(true, "wifi_changed", new { ssid = "Autre" });
    s.Call(false);
    s.OnPrompt = () => s.Printer.Time += 45000;
    s.Call(true, "cancelled");
    s.Call(false);
    s.OnPrompt = () => s.Network = s.Network with { Profile = "Autre" };
    s.Call(true, "wifi_changed");
    s.Call(false);
    s.OnPrompt = () => s.Device = s.Device with { Session = "121" };
    s.Call(true, "changed");
    s.Call(false);
    s.OnPrompt = () => s.Current = null;
    s.Call(true, "cancelled");
    Check(s.Reads == 0 && s.Guard.Count == 0 && s.Printer.Writes.Count == 0);
});
Test("Clé refusée ou changement juste avant écriture", _ =>
{
    var s = new Sharing();
    s.Call(false);
    s.OnRead = () => throw new Exception(Sharing.Sentinel);
    s.Call(true, "wifi_key");
    s.Call(false);
    s.OnRead = () => s.Printer.Time += 60000;
    s.Call(true, "cancelled");
    s.Call(false);
    s.OnRead = () => s.Device = s.Device with { Session = "999" };
    s.Call(true, "changed");
    s.Call(false);
    s.OnRead = null;
    s.OnQuery = () => { if (s.Printer.Writes.Count > 0) s.Network = s.Network with { Ssid = "Autre" }; };
    s.Call(true, "wifi_changed");
    Check(!s.Printer.Writes.Any(w => w.StartsWith("setval")) && s.Guard.Count == 0);
    s.OnQuery = null;
    s.Printer.Refuse.Add("wifi_mode");
    s.Call(false);
    s.Call(true, "refused");
    Check(s.Guard.SequenceEqual([true, false]));
});
Test("Session USB fondée sur une date d’arrivée FILETIME valide", _ =>
{
    const long arrival = 134000000000000000;
    byte[] valid = BitConverter.GetBytes(arrival);
    Check(Usb.Session(0x10, valid) == arrival.ToString());
    var s = new Sharing();
    foreach (var (type, bytes) in new[] { (0x12u, valid), (0x10u, Array.Empty<byte>()), (0x10u, new byte[8]),
        (0x10u, BitConverter.GetBytes(-1L)), (0x10u, BitConverter.GetBytes(long.MaxValue)) })
    {
        string session = Usb.Session(type, bytes);
        Check(session == "");
        s.Device = s.Device with { Session = session };
        s.Call(false, "changed");
        s.Call(false, "changed", new { session = "7" });
    }
    Check(s.Queries == 0 && s.Reads == 0 && s.Printer.Writes.Count == 0);
});
Test("Mise à jour Windows, version stable, signature et restauration", _ =>
{
    var list = JsonSerializer.SerializeToElement(new[] { "v2.9.0-windows", "v2.10.0-windows", "v3.0.0-macos",
        "v4.0.0-windows", "v5.0.0-windows" }.Select((tag, i) => new { tag_name = tag, draft = i == 3, prerelease = i == 4 }));
    Check(Updates.Latest(list, new Version(2, 3, 0)) == new Version(2, 10, 0));
    Check(Updates.Latest(list, new Version(2, 10, 0)) == null);
    using var key = System.Security.Cryptography.RSA.Create();
    key.ImportRSAPublicKey(Convert.FromBase64String(File.ReadAllText("assets/updates.txt")), out var consumed);
    var line = File.ReadAllText("Tests/update-fixture.txt");
    Check(Updates.Verify(line, "simulation.zip", key) == new string('a', 64));
    foreach (var (data, name) in new[] { ("b" + line[1..], "simulation.zip"), (line, "other.zip") })
    {
        try { Updates.Verify(data, name, key); throw new Exception(); }
        catch (InvalidDataException) { }
    }
    var dir = Directory.CreateTempSubdirectory();
    try
    {
        var path = Path.Combine(dir.FullName, "app");
        File.WriteAllText(path, "old");
        try { Updates.Replace(path, path + ".new"); throw new Exception(); }
        catch (FileNotFoundException) { }
        Check(File.ReadAllText(path) == "old");
        File.WriteAllText(path + ".new", "new");
        Updates.Replace(path, path + ".new");
        Check(File.ReadAllText(path) == "new");
    }
    finally { dir.Delete(true); }
});
Test("USB Windows, expiration, lecture concurrente et écriture partielle", _ =>
{
    Check(UsbTransport.Completed(false, 16, 0, 995, true) == 0);
    Check(UsbTransport.Completed(false, 16, 3, 0, true) == 3);
    Check(UsbTransport.Completed(true, 16, 16, 0, false) == 16);
    foreach (var (count, error, expected) in new[] { (3, 0, "usb"), (0, 995, "timeout"), (0, 1167, "absent") })
    {
        try { UsbTransport.Completed(true, 16, count, error, true); throw new Exception(); }
        catch (Issue issue) when (issue.Code == expected) { }
    }
    var service = new Service(() => [Simulation.First], _ => throw new InvalidOperationException(secret), () => new {});
    var reply = service.Run(JsonSerializer.SerializeToElement(new { action = "status", mode = "usb" }));
    Check(!reply.ok && reply.log.Contains("USB Windows") && !reply.log.Contains(secret));
});
Test("Chemin USB x64 et erreurs de détection", _ =>
{
    string path = Usb.ReadPath(buffer =>
    {
        if (buffer == null) return (false, 122, 12u);
        Check(BitConverter.ToUInt32(buffer) == 8);
        System.Text.Encoding.Unicode.GetBytes("USB\0").CopyTo(buffer, 4);
        return (true, 0, 12u);
    });
    Check(path == "USB");
    foreach (var (error, size) in new[] { (5, 12u), (122, 0u), (122, 65537u), (122, 12u) })
    {
        try
        {
            Usb.ReadPath(buffer => buffer == null ? (false, error, size) : (false, 5, size));
            throw new Exception("Énumération partielle acceptée.");
        }
        catch (Issue issue) when (issue.Code == "usb") { }
    }
});
Test("Changement de disponibilité de la session pendant l’ouverture USB manuelle", _ =>
{
    var device = Simulation.First with { Path = @"\\?\USB#MI_00" };
    var unavailable = device with { Session = "" };
    UsbTransport.VerifyOpened(unavailable, [unavailable]);
    foreach (var (before, after) in new[] { (unavailable, device), (device, unavailable) })
    {
        try
        {
            UsbTransport.VerifyOpened(before, [after]);
            throw new Exception("Changement de session accepté.");
        }
        catch (Issue issue) when (issue.Code == "changed") { }
    }
});
Test("Interface USB composée et erreurs génériques distinctes du débranchement", _ =>
{
    var device = Simulation.First with { Path = @"\\?\USB#MI_00" };
    UsbTransport.VerifyOpened(device, [device]);
    try
    {
        UsbTransport.VerifyOpened(device, [device with { Path = @"\\?\USB#MI_01" }]);
        throw new Exception("Interface différente acceptée.");
    }
    catch (Issue issue) when (issue.Code == "changed") { }
    Check(UsbTransport.Failure(6).Code == "usb" && UsbTransport.Failure(31).Code == "usb");
    Check(UsbTransport.Failure(1167).Code == "absent");
});
Test("Profil Windows persistant en connexion manuelle et automatique", _ =>
{
    foreach (int mode in new[] { 0, 4 }) Check(WindowsWifi.PersistentProfile(mode, "Cafe") == "Cafe");
    foreach (int mode in new[] { 1, 2, 3, 5, 6, -1 }) Check(WindowsWifi.PersistentProfile(mode, "Cafe") == "");
});
Test("Profil Windows XML factice, chiffré ou incohérent", _ =>
{
    string Key(string locked, string profile, string ssid, string oneX = "<useOneX>false</useOneX>") =>
        WindowsWifi.ParseKey(System.Text.Encoding.Unicode.GetBytes(Sharing.ProfileXml(locked, profile, ssid, oneX)), Sharing.Personal);
    const string hex = "204361666520";
    const string clear = "<protected>false</protected>";
    Check(Key(clear, "Profil local", hex) == Sharing.Sentinel);
    Check(Key(clear, "Profil local", hex, "") == Sharing.Sentinel);
    Check(Key(clear, "Profil local", hex, "<useOneX>0</useOneX>") == Sharing.Sentinel);
    void Reject(string flag = clear, string profile = "Profil local", string ssid = hex, string oneX = "")
    {
        var s = new Sharing();
        s.Call(false);
        s.OnRead = () => Key(flag, profile, ssid, oneX);
        s.Call(true, "wifi_key");
        Check(s.Printer.Writes.Count == 0 && s.Guard.Count == 0);
    }
    Reject(profile: "Autre");
    Reject(ssid: "00");
    foreach (string flag in new[] { "", "<protected/>", "<protected>true</protected>", "<protected>1</protected>",
                                   clear + "<protected>true</protected>" }) Reject(flag);
    foreach (string oneX in new[] { "<useOneX>true</useOneX>", "<useOneX>1</useOneX>", "<useOneX/>",
                                    "<useOneX>false</useOneX><useOneX>true</useOneX>" }) Reject(oneX: oneX);
});
Test("Profil XML illisible, SSID altéré et feuilles ambiguës", _ =>
{
    string valid = Sharing.ProfileXml("<protected>false</protected>", Sharing.Personal.Profile, "204361666520");
    void RejectXml(string xml, ActiveWifi? network = null)
    {
        try
        {
            WindowsWifi.ParseKey(System.Text.Encoding.Unicode.GetBytes(xml), network ?? Sharing.Personal);
            throw new Exception("Profil XML non conforme accepté.");
        }
        catch (Issue error) when (error.Code == "wifi_key") { Check(!error.Message.Contains(Sharing.Sentinel)); }
    }
    var unsupported = Sharing.Personal with { Ssid = " Café " };
    RejectXml(valid.Replace("204361666520", "204361663F20"), unsupported);
    RejectXml(valid.Replace("204361666520", "20436166C3A920"), unsupported);
    RejectXml(valid.Replace("</SSID>", "<name>Autre</name></SSID>"));
    RejectXml(valid.Replace("</SSID>", "<name> Ca<x/>fe </name></SSID>"));
    RejectXml("");
    RejectXml("<WLANProfile>");
    RejectXml("<!DOCTYPE WLANProfile>" + valid);
    RejectXml(valid.Replace(Sharing.Sentinel, new string('A', 262145)));
    RejectXml(valid.Replace(Sharing.Sentinel, ""));
    RejectXml(valid.Replace($"<keyMaterial>{Sharing.Sentinel}</keyMaterial>", "<keyMaterial/>"));
    foreach (string value in new[] { "Profil local", "204361666520", "WPA2PSK", "AES", "passPhrase", Sharing.Sentinel })
        RejectXml(valid.Replace(value, value.Insert(1, "<x/>")));
});
Test("Authentification refusée avant tout accès au profil Windows", _ =>
{
    foreach (var network in new[] { Sharing.Personal with { Auth = "WPA3SAE" }, Sharing.Personal with { Auth = "WPA2" },
                                    Sharing.Personal with { Auth = "OPEN" }, Sharing.Personal with { Profile = "" } })
    {
        try { WindowsWifi.ReadKey(network); throw new Exception("Authentification non conforme acceptée."); }
        catch (Issue error) when (error.Code == "wifi_key") { }
    }
});
Test("Scan Windows : SSID entre guillemets avec virgule, WEP espacé et blocage token", m =>
{
    m.Answers["wifi_scan"] = "1,\"Cafe, Bar\",02:00:00:00:00:01,WPA2PSK,AES\r\n2,\"Lab, 2\",-64,WPA2PSK,AES\r\n3,Legacy,OPEN, WEP \r\n SSID , AUTH , SIGNAL \r\n";
    var rows = Call(m, "scan").GetProperty("networks");
    Check(rows.GetArrayLength() == 3);
    Check(rows[0].Text("ssid") == "Cafe, Bar" && rows[0].Text("security") == "WPA2PSK");
    Check(rows[1].Text("ssid") == "Lab, 2" && rows[1].Text("security") == "WPA2PSK");
    Check(rows[2].Text("ssid") == "Legacy" && rows[2].Text("security") == "SHARED");
    Call(m, "raw_get", new { name = "wifi_auth_token" }, "invalid");
});
Test("Signal Windows : structure WLAN_BSS_ENTRY, fréquences, résumé 2,4 GHz et validation", _ =>
{
    Check(System.Runtime.InteropServices.Marshal.SizeOf<WindowsWifi.BssEntry>() == 360);
    Check((int)System.Runtime.InteropServices.Marshal.OffsetOf<WindowsWifi.BssEntry>(nameof(WindowsWifi.BssEntry.Rssi)) == 56);
    Check((int)System.Runtime.InteropServices.Marshal.OffsetOf<WindowsWifi.BssEntry>(nameof(WindowsWifi.BssEntry.LinkQuality)) == 60);
    Check((int)System.Runtime.InteropServices.Marshal.OffsetOf<WindowsWifi.BssEntry>(nameof(WindowsWifi.BssEntry.ChannelCenterFrequency)) == 92);
    Check((int)System.Runtime.InteropServices.Marshal.OffsetOf<WindowsWifi.BssEntry>(nameof(WindowsWifi.BssEntry.IeOffset)) == 352);
    Check(WindowsWifi.FrequencyInfo(2437000) == ("2.4", 6));
    Check(WindowsWifi.FrequencyInfo(2484000) == ("2.4", 14));
    Check(WindowsWifi.FrequencyInfo(5180000) == ("5", 36));
    Check(WindowsWifi.FrequencyInfo(5955000) == ("6", 1));
    var samples = new[] {
        new WindowsWifi.RadioSample("Boutique"u8.ToArray(), -64, 72, 6, "2.4"),
        new WindowsWifi.RadioSample("Boutique"u8.ToArray(), -48, 98, 36, "5")
    };
    var mixed = JsonSerializer.SerializeToElement(WindowsWifi.SignalSummary("Boutique", samples, connected: true));
    Check(mixed.Flag("found") && mixed.Flag("found_2ghz") && mixed.GetProperty("rssi").GetInt32() == -64 &&
          mixed.Text("rating") == "good" && mixed.Text("best_other_band") == "5");
    var only5 = JsonSerializer.SerializeToElement(WindowsWifi.SignalSummary("Boutique", [samples[1]]));
    Check(only5.Flag("found") && !only5.Flag("found_2ghz") && only5.Text("band") == "5");
    var absent = JsonSerializer.SerializeToElement(WindowsWifi.SignalSummary("Boutique", []));
    Check(!absent.Flag("found") && absent.Text("rating") == "absent");
    var cw = new ComputerWifi(() => Sharing.Personal, _ => "", () => [], _ => throw new Exception(), Timing.SystemClock,
        () => new { networks = Array.Empty<object>() }, ssid => WindowsWifi.SignalSummary(ssid, samples));
    long now = Timing.SystemClock.Now();
    var ok = cw.MeasureSignal(JsonSerializer.SerializeToElement(new { action = "computer_wifi_signal", ssid = "Boutique" }), now, () => true);
    Check(ok.ok);
    var bad = cw.MeasureSignal(JsonSerializer.SerializeToElement(new { action = "computer_wifi_signal", ssid = "" }), now, () => true);
    Check(!bad.ok);
    var extra = cw.MeasureSignal(JsonSerializer.SerializeToElement(new { action = "computer_wifi_signal", ssid = "Boutique", extra = "x" }), now, () => true);
    Check(!extra.ok);
    var expired = cw.MeasureSignal(JsonSerializer.SerializeToElement(new { action = "computer_wifi_signal", ssid = "Boutique" }), now - 45000, () => true);
    Check(!expired.ok);
});
Console.WriteLine($"{count} scénarios du moteur Windows validés.");
return 0;
