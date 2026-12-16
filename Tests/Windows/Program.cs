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
    Check(Call(m, "status").Flag("alive"));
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
    var r = Call(m, "wifi", new { static_ip = "192.168.2.44", netmask = "255.255.255.0", gateway = "192.168.2.1" });
    Check(Call(m, "verify", r).Flag("verified"));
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
Console.WriteLine($"{count} scénarios du moteur Windows validés.");
return 0;
