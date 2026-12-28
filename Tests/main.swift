import Foundation
import CoreWLAN
import Security

// No USB or LAN access. A deterministic TP85H simulation reproduces the empty
// packets and fragment boundaries measured on the Mac.
var cases = 0, failures = 0
struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}
func check(_ value: @autoclosure () throws -> Bool, _ why: String = "Assertion", line: Int = #line) throws {
    if try !value() { throw Failure("\(why) (ligne \(line))") }
}
func test(_ name: String, _ block: () throws -> Void) {
    cases += 1
    do { try block(); print("✓", name) }
    catch { failures += 1; print("ÉCHEC", name, error) }
}
func rejects(_ code: String, _ block: () throws -> Void) throws {
    do { try block(); throw Failure("Erreur \(code) attendue") }
    catch let error as Issue { try check(error.code == code, "Reçu \(error.code) au lieu de \(code)") }
}

let device = USBDevice(vendor: 0x20d1, product: 0x7009, address: 1, model: "TP85H", serial: "TP85HV0001", location: "4", session: "120")
let other = USBDevice(vendor: 0x20d1, product: 0x7009, address: 2, model: "TP85H", serial: "TP85HV0002", location: "8", session: "101")
let sample: Object = ["mode": "usb", "usb_id": device.id, "session": device.session, "confirmed": true, "ssid": "  Boutique  ",
                      "password": "no-log-secret-2026", "auth": "WPA2PSK", "verbose": true]
let settings: [String: String] = ["eth_ip": "192.168.10.32", "eth_dhcp": "enable", "eth_mask": "255.255.255.0",
    "eth_gateway": "192.168.10.1", "eth_mac": "02:00:00:00:00:32", "switch_wifi_eth": "wifi", "serial_no": "TP85HV00019", "wifi_mac": "6C:C4:12:34:56:78", "wifi_mode": "2",
    "wifi_ap_name": "AP TP85", "wifi_ap_ip": "192.168.1.1", "wifi_ap_auth": "WPA/WPA2-PSK", "wifi_ap_channel": "6",
    "wifi_sta_name": "Old", "wifi_sta_ip": "0.0.0.0", "wifi_sta_auth": "OPEN", "wifi_sta_encry": "", "wifi_dhcp": "enable"]

final class Mock: Transport {
    let description = "Simulation"
    var saved = settings, staged = settings
    var replies = [[UInt8]]()
    var time = 0.0
    var writes: [String] = []
    var buzzer = [[UInt8]]()
    var tickets = 0
    var interface = "wifi"
    var silent = Set<String>(), refuse = Set<String>(), ignore = Set<String>()
    var disconnectedOn = "", disconnected = false
    var allSilent = false
    var answers: [String: String] = [:]
    var scan = "1\tCafe\tWPA2-PSK\tAES\t-41\r\n2\tCafe\tWPA2PSK\tAES\r3\tLibre\tOPEN\t-77\n4\t\tWEP\r\n"
    var timing: Timing { Timing(now: { self.time }, sleep: { self.time += $0 }) }
    var printer: Printer { Printer(self, clock: timing) }
    var wifiLink = "unknown", escposID = "TP85HV0001"
    var service: Service { Service(clock: timing, devices: { [device] }, open: { _, _ in self },
                                   probe: { _, _ in self.wifiLink }) }

    func read(milliseconds: Int) throws -> [UInt8] {
        if disconnected { throw Issue("Débranchée", "absent") }
        time += 0.002
        return replies.isEmpty ? [] : replies.removeFirst()
    }
    func write(_ bytes: [UInt8]) throws {
        if bytes.starts(with: [0x1b, 0x65]) || bytes.starts(with: [0x12, 0x10]) {
            buzzer.append(bytes)
            return
        }
        if bytes == [0x1d, 0x49, 68] {
            writes.append("GS I 68")
            if !allSilent && !silent.contains("serial_id") {
                replies += [[0x5f], [], Array(escposID.utf8) + [0]]
            }
            return
        }
        if bytes == [0x10, 4, 1] {
            writes.append("status")
            if !allSilent && !silent.contains("status") { replies += [[], [], [0x16]] }
            return
        }
        if bytes.starts(with: [0x1b, 64]) { tickets += 1; return }
        guard bytes.starts(with: Printer.prefix), bytes.suffix(2) == [13, 10] else { throw Failure("En-tête HPRT") }
        let text = String(decoding: bytes.dropFirst(Printer.prefix.count).dropLast(2), as: UTF8.self)
        writes.append(text)
        let args = text.components(separatedBy: "\"")
        guard args.count == 3 || args.count == 5 else { throw Failure("Cadrage HPRT") }
        let name = args[1]
        if allSilent { return }
        if disconnectedOn == name { disconnected = true; return }
        var result = "OK"
        if refuse.contains(name) || (text.hasPrefix("setval") && refuse.contains("set_" + name)) { result = "ERROR" }
        else if text.hasPrefix("setval") {
            if !ignore.contains(name) { staged[name] = args[3] }
        } else if text.hasPrefix("getval") {
            result = name == "switch_wifi_eth" ? interface : staged[name] ?? ""
        } else if name == "wifi_scan" { result = scan }
        else if name == "wifi_read_params" { staged = saved }
        else if name == "wifi_update_params" { saved = staged }
        else if name == "reset_printer" { interface = staged["switch_wifi_eth"] ?? "" }
        if silent.contains(name) && !text.hasPrefix("getval") { return }
        if silent.contains("get_" + name) && text.hasPrefix("getval") { return }
        if !text.hasPrefix("setval") { result = answers[name] ?? result }
        let payload = Array((result.hasSuffix("\r\n") ? result : result + "\0").utf8)
        replies += [[], [], Array(payload.prefix(4)), [], [], Array(payload.dropFirst(4))]
    }
    func run(_ action: String, params: Object = [:], base: Object = sample) -> Object {
        var request = base
        request.merge(params) { _, rhs in rhs }
        request["action"] = action
        return service.run(request)
    }
}
func data(_ result: Object, _ code: String? = nil, line: Int = #line) throws -> Object {
    guard let d = result["data"] as? Object else { throw Failure("Réponse manquante (\(line))") }
    if let code {
        try check(result["ok"] as? Bool == false && d.text("code") == code, "Erreur \(code) attendue, reçu \(d.text("code"))", line: line)
    } else { try check(result["ok"] as? Bool == true, d.text("error"), line: line) }
    return d
}


// Test-only JSON lines adapter so Playwright can drive the real Service and
// printer protocol through a stateful simulated USB device.
func simulate() throws {
    let mock = Mock()
    var available = [device]
    var generation = device.session
    var lost = 0
    var powered = true
    var commands: [String] = []
    mock.interface = "eth"
    let service = Service(clock: mock.timing, devices: {
        if lost > 0 { lost -= 1; return [] }
        return powered ? available.map { d in
            USBDevice(vendor: d.vendor, product: d.product, address: d.address,
                      model: d.model, serial: d.serial, location: d.location, session: generation)
        } : []
    }, open: { _, _ in mock }, probe: { _, _ in mock.wifiLink })
    let bytes = Data("  Boutique  ".utf8), bssid = "02:00:00:00:00:10"
    var wifiMode = ""
    var signalPreset: Object?
    let radio = WiFiRadio(bytes: bytes, bssid: bssid, security: [.wpa3Transition], band2GHz: true,
                          rssi: -62, noise: -94, channel: 6, band: "2.4")
    let sharing = ComputerWiFi(current: { _ in
        try ActiveWiFi(bytes: bytes, security: .wpa3Personal, interface: "simulation", bssid: bssid,
                       radios: wifiMode == "mixed" ? [radio] : [])
    }, nearby: { [radio] }, signal: { ssid in
        if let preset = signalPreset {
            var copy = preset
            copy["ssid"] = ssid
            return copy
        }
        return WiFiRadio.signalSummary(for: ssid, radios: [radio], connected: ssid == "  Boutique  ",
                                       liveRSSI: -62, liveNoise: -94, liveChannel: 6, liveBand: "2.4")
    }, password: { _ in "fake-sharing-key-42" })
    let window = ComputerWiFi.Window(generation: 1, elapsed: { .seconds(0) }, valid: { true },
        requestAccess: { true }, confirm: { _, _ in true }, writing: { _ in true })
    while let line = readLine() {
        let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! Object
        let action = request.text("action")
        var output: Object = ["ok": true, "data": Object()]
        switch action {
        case "_fixture":
            if let value = request["power"] as? Bool { powered = value }
            if let value = request["multi"] as? Bool { available = value ? [device, other] : [device] }
            if let value = request["mode"] as? String { mock.interface = value }
            if let value = request["refuse"] as? [String] { mock.refuse = Set(value) }
            if let value = request["ignore"] as? [String] { mock.ignore = Set(value) }
            if let value = request["scan"] as? String { mock.scan = value }
            if let value = request["nativeWifi"] as? String { wifiMode = value }
            if let value = request["ip"] as? String { mock.saved["wifi_sta_ip"] = value }
            if let value = request["ssid"] as? String { mock.saved["wifi_sta_name"] = value }
            if let value = request["client"] as? Bool { mock.saved["wifi_mode"] = value ? "1" : "2" }
            if let value = request["auth"] as? String { mock.saved["wifi_sta_auth"] = value }
            if let value = request["link"] as? String { mock.wifiLink = value }
            if let value = request["btName"] as? String { mock.saved["bt_name"] = value }
            if let value = request["btStatus"] as? String { mock.saved["bt_status"] = value }
            if let value = request["cipher"] as? String { mock.answers["wifi_sta_encry"] = value }
            if let value = request["signal"] as? Object { signalPreset = value }
            output["data"] = ["commands": commands]
        case "copy", "writing": break
        case "discover": output["data"] = ["devices": [["name": "TP85H", "ip": "192.168.10.82", "port": 9100]]]
        default:
            if action != "detect_usb" { commands.append(action) }
            if action == "computer_wifi_signal" {
                output = sharing.measureSignal(request, window: window)
            } else {
                output = action.hasPrefix("computer_wifi_") ? sharing.run(request, service: service, window: window) : service.run(request)
            }
            let data = output["data"] as? Object
            if (data?["pending"] as? Bool) == true {
                generation = String((Int(generation) ?? 0) + 1)
                lost = 1
            }
        }
        let bytes = try JSONSerialization.data(withJSONObject: output)
        FileHandle.standardOutput.write(bytes + Data([10]))
    }
}
if CommandLine.arguments.dropFirst().first == "--simulate" {
    try simulate()
    exit(0)
}

test("Mise à jour macOS, version stable, signature et échange atomique") {
    let list = ["v2.9.0-macos", "v2.10.0-macos", "v3.0.0-windows", "v4.0.0-macos", "v5.0.0-macos"].enumerated().map {
        Updates.Release(tag_name: $0.element, draft: $0.offset == 3, prerelease: $0.offset == 4)
    }
    try check(Updates.latest(list, installed: "2.3.0") == "2.10.0")
    try check(Updates.latest(list, installed: "2.10.0") == nil)
    let der = Data(base64Encoded: try String(contentsOfFile: "assets/updates.txt", encoding: .utf8), options: .ignoreUnknownCharacters)!
    let key = SecKeyCreateWithData(der as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA,
        kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil)!
    let line = try String(contentsOfFile: "Tests/update-fixture.txt", encoding: .utf8)
    try check(Updates.verify(line, name: "simulation.zip", key: key) == String(repeating: "a", count: 64))
    try rejects("invalid") { _ = try Updates.verify(line, name: "other.zip", key: key) }
    try rejects("invalid") { _ = try Updates.verify("b" + line.dropFirst(), name: "simulation.zip", key: key) }
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: folder) }
    let app = folder.appendingPathComponent("app"), staged = folder.appendingPathComponent("new")
    try Data([1]).write(to: app)
    try Data([2]).write(to: staged)
    try Updates.swap(app, staged)
    try check(Data(contentsOf: app) == Data([2]) && Data(contentsOf: staged) == Data([1]))
}

test("Lecture USB vide, réponse fragmentée et terminaison NUL") {
    let m = Mock()
    try check(try m.printer.alive())
    try check(try m.printer.get("wifi_mac") == settings["wifi_mac"])
    try check(m.writes.last == "getval \"wifi_mac\"")
    try check(m.time < 0.3)
}
test("Fin sans NUL, espaces significatifs, échéance absolue") {
    let m = Mock()
    m.replies = [[], Array(" ss".utf8), [], Array("id ".utf8)]
    try check(try m.printer.response(timeout: 0.9) == " ssid ")
    try check(m.time > 0.18 && m.time < 0.5)
    let before = m.time
    try check(try m.printer.response(timeout: 1) == "")
    try check(m.time - before <= 1.02)
}
test("Silence complet sans faux positif") {
    let m = Mock()
    m.allSilent = true
    _ = try data(m.run("status"), "timeout")
    try check(m.time < 15)
}
test("État HPRT même sans réponse au statut ESC/POS") {
    let m = Mock()
    m.silent = ["status"]
    let s = try data(m.run("status"))
    try check(s["alive"] as? Bool == true && s["escpos_responsive"] as? Bool == false && s.text("mode") == "ap" && s.text("ssid") == "AP TP85")
}
test("Bip interne, volume, refus et identité réseau") {
    let m = Mock()
    var params: Object = ["setting": "beep", "count": 2, "duration": 3, "interval": 4]
    _ = try data(m.run("receipt_settings", params: params, base: [:]), "confirmation")
    for value in ["0", "256", "-1", "3.5"] {
        params["count"] = value
        _ = try data(m.run("receipt_settings", params: params), "invalid")
    }
    _ = try data(m.run("receipt_settings", params: ["setting":"volume", "level":5]), "invalid")
    _ = try data(m.run("receipt_settings", params: ["mode":"net", "serial":"OTHER", "setting":"silent"]), "changed")
    try check(m.buzzer.isEmpty)
    params["count"] = 2
    let response = try data(m.run("receipt_settings", params: params))
    try check(response["acknowledged"] as? Bool == false)
    _ = try data(m.run("receipt_settings", params: ["setting":"silent"]))
    _ = try data(m.run("receipt_settings", params: ["setting":"volume", "level":3]))
    try check(m.buzzer == [[27,101,1,18,40,65,5,0,97,100,2,3,4], [27,101,0], [18,16,3]])
}
test("IP, DHCP, masque, passerelle et MAC Ethernet au branchement") {
    let m = Mock()
    let wifi = try data(m.run("status"))
    try check(wifi.text("eth_ip").isEmpty && !m.writes.contains { $0.contains("eth_ip") })
    m.interface = "eth"
    m.refuse = ["wifi_read_params"]
    let wired = try data(m.run("status"))
    for name in ["eth_ip", "eth_dhcp", "eth_gateway", "eth_mask", "eth_mac"] {
        try check(wired.text(name) == settings[name])
    }
    m.answers = ["eth_ip": "0.0.0.0", "eth_gateway": "ERROR", "eth_mac": "??"]
    let refreshed = try data(m.run("status"))
    try check(refreshed.text("eth_ip").isEmpty && refreshed.text("eth_gateway").isEmpty && refreshed.text("eth_mac").isEmpty)
}
test("Aucune IP Wi-Fi annoncée quand Ethernet actif") {
    let m = Mock()
    m.interface = "eth"
    let s = try data(m.run("status"))
    try check(s.text("ip").isEmpty && s.text("ssid").isEmpty && s.text("interface") == "eth")
    _ = try data(m.run("wifi"), "ethernet")
    _ = try data(m.run("scan"), "ethernet")
    try check(!m.writes.contains { $0.hasPrefix("setval") })
}
test("Changement d’interface, redémarrage unique, aucune réinitialisation") {
    let m = Mock()
    m.interface = "eth"
    _ = try data(m.run("switch", params: ["target": "wifi"]))
    try check(m.writes == ["getval \"switch_wifi_eth\"", "setval \"switch_wifi_eth\" \"wifi\"", "do \"reset_printer\""])
    try check(m.interface == "wifi")
    _ = try data(m.run("switch", params: ["target": "wifi"]))
    try check(m.writes.count == 4)
}
test("Aucun redémarrage après refus de bascule") {
    let m = Mock()
    m.refuse = ["set_switch_wifi_eth"]
    _ = try data(m.run("switch", params: ["target": "eth"]), "refused")
    try check(m.writes.count == 2 && !m.writes.contains("do \"reset_printer\""))
}
test("Imprimantes identiques, sélection explicite et nouvelle session") {
    try rejects("multiple") { _ = try USBDevice.select([device, other], id: "") }
    try rejects("multiple") { _ = try USBDevice.select([device, other], id: "20d1:7009") }
    try rejects("absent") { _ = try USBDevice.select([other], id: device.id) }
    try rejects("changed") { _ = try USBDevice.select([device], id: device.id, session: "119") }
    try check(try USBDevice.select([device, other], id: other.id).serial == other.serial)
}
test("Liste passive et commande sans sélection ambiguë") {
    let m = Mock()
    let found = try data(m.run("detect_usb"))
    try check((found["devices"] as? [Object])?.count == 1 && m.writes.isEmpty)
    _ = try data(m.run("wifi", params: ["usb_id": "ffff:ffff"]), "absent")
    _ = try data(m.run("wifi", params: ["session": "199"]), "changed")
    try check(m.writes.isEmpty)
}
test("Scan des réseaux fragmenté, doublons, réseau masqué") {
    let m = Mock()
    let rows = try m.printer.scan()
    try check(rows.count == 2 && rows[0].text("ssid") == "Cafe" && rows[0].text("security") == "WPA2PSK" && rows[1].text("security") == "OPEN")
}
test("Scan avec accusé anticipé et données tardives") {
    let m = Mock()
    m.replies = [Array("OK\0".utf8)] + Array(repeating: [], count: 145) + [Array("1\tWifi\tWPA/WPA2-PSK\r\n\0".utf8)]
    let rows = Printer.networks(try m.printer.collect(timeout: 16, idle: 1.2, scan: true))
    try check(rows.count == 1 && rows[0].text("security") == "WPA2PSK")
}
test("Scan vide distinct d’un échec de transport") {
    let m = Mock()
    m.scan = ""
    try check(try m.printer.scan().isEmpty)
    m.silent = ["wifi_scan"]
    try rejects("scan") { _ = try m.printer.scan() }
}
test("Plan STA, redémarrage, relecture et confidentialité") {
    let m = Mock()
    let receipt = m.run("wifi")
    let info = try data(receipt)
    try check(info["pending"] as? Bool == true)
    try check(info["acknowledged"] as? Bool == true)
    try check(m.saved["wifi_sta_password"] == sample.text("password"))
    try check(m.saved["wifi_sta_name"] == sample.text("ssid"))
    try check(m.saved["wifi_mode"] == "1" && m.saved["wifi_dhcp"] == "enable")
    try check(m.writes.last == "do \"wifi_update_params\"")
    let checkResult = m.run("verify", params: ["expected": info["expected"]!])
    try check(try data(checkResult)["verified"] as? Bool == true)
    for result in [receipt, checkResult] {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
        try check(!json.contains(sample.text("password")))
    }
    try check(!m.writes.contains("getval \"wifi_sta_password\""))
}
test("Ancien SSID ou lecture sans confirmation ne valide jamais le plan") {
    let m = Mock()
    let info = try data(m.run("wifi"))
    m.saved["wifi_sta_name"] = "Autre"
    let proof = try data(m.run("verify", params: ["expected": info["expected"]!]))
    try check(proof["verified"] as? Bool == false)
    try check(proof["mismatched"] as? [String] == ["wifi_sta_name"])
    m.saved["wifi_sta_name"] = sample.text("ssid")
    m.silent = ["wifi_read_params"]
    try check(try data(m.run("verify", params: ["expected": info["expected"]!]))["verified"] as? Bool == false)
}
test("Erreur explicite et absence de confirmation de clé empêchent la validation") {
    for name in ["wifi_mode", "wifi_sta_name", "wifi_dhcp", "wifi_sta_auth", "wifi_sta_encry", "wifi_sta_password"] {
        let m = Mock()
        m.refuse = [name]
        _ = try data(m.run("wifi"), "refused")
        try check(!m.writes.contains("do \"wifi_update_params\""))
    }
    let m = Mock()
    m.silent = ["wifi_sta_password"]
    _ = try data(m.run("wifi"), "unconfirmed")
    try check(!m.writes.contains("do \"wifi_update_params\""))
}
test("Interface et module Wi-Fi normalisés sans toucher au SSID") {
    let m = Mock()
    m.interface = " eth \r\n"
    _ = try data(m.run("wifi"), "ethernet")
    try check(!m.writes.contains { $0.hasPrefix("setval") })
    m.interface = " wifi "
    m.silent = ["wifi_read_params", "wifi_sta_name", "wifi_dhcp"]
    m.answers = ["wifi_mac": " 6C:C4:12:34:56:78 ", "wifi_mode": " 2\r\n", "wifi_dhcp": " enable "]
    let expected = try data(m.run("wifi"))["expected"] as? [String: String]
    try check(expected?["switch_wifi_eth"] == "wifi" && m.saved["wifi_sta_name"] == sample.text("ssid"))
}
test("Canal AP sans accusé, valeur indisponible ou refus") {
    for reply in ["", "-", "?", " ", "ERROR", " FAIL ", "NG", "OK"] {
        let m = Mock()
        m.silent = ["wifi_ap_channel"]
        m.answers["wifi_ap_channel"] = reply
        let accepted = ["", "-", "?", " "].contains(reply)
        _ = try data(m.run("ap"), accepted ? nil : "unconfirmed")
        try check(m.writes.contains("do \"wifi_update_params\"") == accepted)
    }
}
test("Écriture silencieuse contrôlée avant validation") {
    let m = Mock()
    m.silent = ["wifi_sta_name"]
    _ = try data(m.run("wifi"))
    try check(m.writes.contains("getval \"wifi_sta_name\""))
    let n = Mock()
    n.silent = ["wifi_sta_name"]
    n.ignore = ["wifi_sta_name"]
    _ = try data(n.run("wifi"), "unconfirmed")
    try check(!n.writes.contains("do \"wifi_update_params\""))
}
test("Mise à jour refusée ou interrompue au redémarrage") {
    let m = Mock()
    m.refuse = ["wifi_update_params"]
    _ = try data(m.run("wifi"), "refused")
    let n = Mock()
    n.disconnectedOn = "wifi_update_params"
    let receipt = try data(n.run("wifi"))
    try check(receipt["pending"] as? Bool == true && receipt["acknowledged"] as? Bool == false)
}
test("Débranchement avant la dernière commande") {
    let m = Mock()
    m.disconnectedOn = "wifi_sta_auth"
    _ = try data(m.run("wifi"), "absent")
    try check(!m.writes.contains("do \"wifi_update_params\""))
}
test("SSID et clé invalides bloqués avant toute écriture") {
    for params: Object in [["ssid": ""], ["ssid": " "], ["ssid": "Nom\nTest"], ["ssid": "Réseau"], ["ssid": String(repeating: "W", count: 33)],
                           ["password": "short"], ["password": "bad\"value!"], ["password": "abcdefgh\0"], ["password": String(repeating: "g", count: 64)],
                           ["auth": "WPA3"], ["auth": "SHARED", "password": "12345", "wep_keyid": "5"], ["encry": "ABC"],
                           ["static_ip": "10.0.0.1"], ["static_ip": "10.0.0.1", "gateway": "10.0.0.2"],
                           ["static_ip": "10.0.0.1", "netmask": "255.255.255.0"],
                           ["static_ip": "192.999.10.0"], ["static_ip": "0.0.0.0"], ["static_ip": "10.0.0.1", "netmask": "255.0.0.0", "gateway": "11.0.0.2"]] {
        let m = Mock()
        _ = try data(m.run("wifi", params: params), "invalid")
        try check(m.writes.isEmpty)
    }
}
test("Réseau ouvert, clé WEP et clé hexadécimale") {
    let m = Mock()
    _ = try data(m.run("wifi", params: ["auth": "OPEN"]))
    try check(!m.writes.contains { $0.contains("password") })
    try check(m.saved["wifi_sta_encry"] == "NONE")
    _ = try data(m.run("wifi", params: ["auth": "SHARED", "password": "ABCDE", "wep_keyid": "2"]))
    try check(m.saved["wifi_wep_keyid"] == "2")
    _ = try data(m.run("wifi", params: ["password": String(repeating: "f", count: 64)]))
}
test("IP fixe, masque et passerelle") {
    let m = Mock()
    let r = try data(m.run("wifi", params: ["static_ip": " 192.168.4.42\r\n", "netmask": " 255.255.255.0\r\n", "gateway": " 192.168.4.1\r\n"]))
    try check(m.saved["wifi_dhcp"] == "disable" && m.saved["wifi_gatew"] == "192.168.4.1" && m.saved["wifi_netmask"] == "255.255.255.0")
    let s = try data(m.run("verify", params: ["expected": r["expected"]!]))
    try check(s["verified"] as? Bool == true && s.text("ip") == "192.168.4.42")
    _ = try data(m.run("wifi", params: ["static_ip": " \r\n"]))
    try check(m.saved["wifi_dhcp"] == "enable")
}
test("Point d’accès et contrôle du canal") {
    let m = Mock()
    _ = try data(m.run("ap", params: ["channel": "0"]), "invalid")
    let r = try data(m.run("ap", params: ["channel": "11", "ip_ap": "192.168.5.1"]))
    let s = try data(m.run("verify", params: ["expected": r["expected"]!]))
    try check(s["verified"] as? Bool == true && s.text("mode") == "ap")
}
test("Validation des commandes et confirmations") {
    let m = Mock()
    for a in ["ap", "wifi", "switch", "raw_set", "raw_do", "wifi_default"] {
        _ = try data(m.run(a, params: ["confirmed": false]), "confirmation")
    }
    for name in ["", "wifi_sta_password", "wifi_ap_password", "test\r\n", "model\""] {
        _ = try data(m.run("raw_get", params: ["name": name]), "invalid")
    }
    try check(m.writes.isEmpty)
}
test("Vérification d’identité réseau avant toute opération") {
    let m = Mock()
    _ = try data(m.run("wifi", params: ["mode": "net", "serial": "Other"]), "changed")
    try check(!m.writes.contains { $0.hasPrefix("setval") })
    _ = try data(m.run("identify", params: ["mode": "net", "serial": settings["serial_no"]!]))
}
test("Redémarrage après bascule refusé, silencieux ou interrompu") {
    for reply in ["ERROR", "NG", "", "disconnect"] {
        let m = Mock()
        if reply == "disconnect" { m.disconnectedOn = "reset_printer" }
        else { m.answers["reset_printer"] = reply }
        let refused = ["ERROR", "NG"].contains(reply)
        let result = try data(m.run("switch", params: ["target": "eth"]), refused ? "refused" : nil)
        if !refused { try check(result["pending"] as? Bool == true) }
        try check(m.writes.filter { $0 == "do \"reset_printer\"" }.count == 1)
    }
}
test("Accusé des commandes de configuration sans nouvel envoi") {
    for (action, name) in [("config_page", "configguration_page"), ("wifi_default", "wifi_default")] {
        for reply in ["ERROR", "FAIL", "NG", "OK", ""] {
            let m = Mock()
            if reply.isEmpty { m.silent = [name] }
            else { m.answers[name] = reply }
            let refused = !reply.isEmpty && reply != "OK"
            let result = try data(m.run(action), refused ? "refused" : nil)
            if !refused { try check(result["acknowledged"] as? Bool == (reply == "OK")) }
            if reply.isEmpty { try check(result.text("message").contains("sans confirmation")) }
            try check(m.writes == ["do \"\(name)\""] && m.replies.joined().isEmpty)
        }
        let m = Mock()
        m.disconnectedOn = name
        if action == "wifi_default" {
            let result = try data(m.run(action))
            try check(result["acknowledged"] as? Bool == false && result.text("message").contains("redémarrage"))
        } else { _ = try data(m.run(action), "absent") }
        try check(m.writes.count == 1)
    }
}
test("Ticket de test et page de configuration séparés des réglages") {
    let m = Mock()
    _ = try data(m.run("test"))
    _ = try data(m.run("config_page"))
    try check(m.tickets == 1 && m.writes == ["do \"configguration_page\""])
}
test("Adresse MAC, IP et accusés de réception") {
    try check(!validMAC("01:23-45:67:89:AB") && !validMAC("0123456789AB:") && !validMAC("０１２３４５６７８９ＡＢ"))
    try check(validMAC("0123456789ab") && validMAC("01-23-45-67-89-ab"))
    try check(!validMAC("00-00-00-00-00-00") && !validMAC("ERROR") && validMAC("01:23:45:67:89:AB"))
    try check(!validIPv4("256.0.0.1") && !validIPv4("255.255.255.255") && !validIPv4("127.0.0.1") && validIPv4("192.168.10.1"))
    try check(Printer.isOK("OK\0OK\r\n") && !Printer.isOK("OK\0ERROR") && !Printer.isOK(""))
}

test("Scan précédé d’un NUL, plusieurs lignes terminées séparément") {
    let m = Mock()
    m.replies = [[0]] + Array(repeating: [], count: 250)
    m.replies += [Array("1\tAtelier\tWPA2PSK\0".utf8), [], [], Array("2\tBoutique\tOPEN\0".utf8)]
    let rows = Printer.networks(try m.printer.collect(timeout: 16, idle: 1.2, scan: true))
    try check(rows.count == 2 && rows[1].text("ssid") == "Boutique")
}
test("Clé WEP et chiffrement vide pour un réseau ouvert") {
    let m = Mock()
    let w = try data(m.run("wifi", params: ["auth": "SHARED", "password": "ABCDE", "wep_keyid": "3"]))
    try check(try data(m.run("verify", params: ["expected": w["expected"]!]))["verified"] as? Bool == true)
    let o = try data(m.run("wifi", params: ["auth": "OPEN"]))
    m.saved["wifi_sta_encry"] = ""
    try check(try data(m.run("verify", params: ["expected": o["expected"]!]))["verified"] as? Bool == true)
}
test("TP85H : chiffrement WPA2 explicitement vide, refusé ou différent") {
    let m = Mock()
    let receipt = try data(m.run("wifi"))
    let proof: Object = ["expected": receipt["expected"]!, "links": true]
    m.saved["wifi_sta_encry"] = ""
    m.saved["wifi_sta_ip"] = "192.168.10.81"
    m.saved["bt_name"] = "Caisse"
    m.wifiLink = "connected"
    let result = try data(m.run("verify", params: proof))
    try check(result["verified"] as? Bool == true && result["cipher_unreported"] as? Bool == true)
    try check(result.text("wifi_link") == "connected" && (result["raw"] as? Object)?.text("bt_name") == "Caisse")
    for value in ["ERROR", "TKIP", "-", "FAIL"] {
        m.saved["wifi_sta_encry"] = value
        let bad = try data(m.run("verify", params: proof))
        try check(bad["verified"] as? Bool == false && bad["cipher_unreported"] as? Bool == false)
    }
    try check(m.writes.filter { $0 == "do \"wifi_update_params\"" }.count == 1)
}
test("Identité réseau : numéros ESC/POS complets et indépendants du numéro HPRT") {
    let m = Mock()
    m.saved["wifi_mode"] = "1"
    m.saved["wifi_sta_ip"] = "192.168.10.81"
    let usb = try data(m.run("status", params: ["links": true]))
    try check(usb.text("escpos_serial") == m.escposID && usb.text("serial") != m.escposID)
    let target: Object = ["mode": "net", "ip": "192.168.10.81", "serial": settings["serial_no"]!,
                          "escpos_serial": usb.text("escpos_serial")]
    m.answers["serial_no"] = ""
    try check(try data(m.run("identify", params: target)).text("via") == "escpos")
    _ = try data(m.run("wifi", params: target), "changed")
    m.escposID += "0"
    _ = try data(m.run("identify", params: target), "changed")
    m.silent = ["serial_id"]
    _ = try data(m.run("identify", params: target), "unverified")
    m.answers["serial_no"] = settings["serial_no"]
    try check(try data(m.run("identify", params: target)).text("via") == "serial")
    m.answers["serial_no"] = "Autre"
    _ = try data(m.run("identify", params: target), "changed")
    try check(!m.writes.contains { $0.hasPrefix("setval") })
}
test("Identité ESC/POS : trame incomplète et adresses hors LAN") {
    let m = Mock()
    m.silent = ["serial_id"]
    for malformed in ["_Test", "Test\0", "_\0", "_abc\0d\0", "_ABC X\0", "OK\0"] {
        m.replies = [Array(malformed.utf8)]
        try check(try m.printer.escposSerial().isEmpty)
    }
    try check(["192.168.10.81", "10.1.1.5", "172.16.0.10", "172.31.12.3"].allSatisfy(PrinterLink.local))
    try check(!["127.0.0.1", "172.32.0.10", "1.1.1.1", "10.0.0.1\n"].contains(where: PrinterLink.local))
}
test("Un paramètre non lu ne confirme pas une mise à jour") {
    let m = Mock()
    let r = try data(m.run("wifi"))
    m.silent = ["get_wifi_sta_encry"]
    let result = try data(m.run("verify", params: ["expected": r["expected"]!]))
    try check(result["verified"] as? Bool == false && result["missing"] as? [String] == ["wifi_sta_encry"])
}
test("Retour en Ethernet après mise à jour") {
    let m = Mock()
    let r = try data(m.run("wifi"))
    m.interface = "eth"
    let result = try data(m.run("verify", params: ["expected": r["expected"]!]))
    try check(result["verified"] as? Bool == false)
}
test("Modèle sans sélecteur ni module détectable") {
    let m = Mock()
    m.interface = ""
    m.saved["wifi_mac"] = "00:00:00:00:00:00"
    m.saved["wifi_mode"] = ""
    let s = try data(m.run("status"))
    try check(s["wifi_module"] as? Bool == false)
    _ = try data(m.run("wifi"), "module")
    try check(!m.writes.contains { $0.hasPrefix("setval") })
}
test("Réponse continue et volume excessif sont bornés") {
    let m = Mock()
    m.replies = Array(repeating: [1], count: 500)
    try rejects("busy") { try m.printer.drain() }
    m.replies = [Array(repeating: 1, count: 131073)]
    try rejects("protocol") { _ = try m.printer.collect(timeout: 1.0) }
}
test("Scan avec virgule dans un SSID entre guillemets et WEP espacé") {
    let row = Printer.scanRow("1,\"Cafe, Bar\",02:00:00:00:00:01,WPA2PSK,AES")
    try check(row?["ssid"] == "Cafe, Bar" && row?["security"] == "WPA2PSK")
    let sigRow = Printer.scanRow("2,\"Lab, 2\",-64,WPA2PSK,AES")
    try check(sigRow?["ssid"] == "Lab, 2" && sigRow?["security"] == "WPA2PSK")
    let wepRow = Printer.scanRow("3,Legacy,OPEN, WEP ")
    try check(wepRow?["ssid"] == "Legacy" && wepRow?["security"] == "SHARED")
    try check(Printer.scanRow(" SSID , AUTH , SIGNAL ") == nil)
}
test("Blocage des lectures brutes contenant token") {
    let m = Mock()
    _ = try data(m.run("raw_get", params: ["name": "wifi_auth_token"]), "invalid")
    try check(m.writes.isEmpty)
}

transportTests()
computerWiFiTests()

print("\(cases) scénarios, \(failures) échec(s).")
if failures > 0 { exit(1) }
