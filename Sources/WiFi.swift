import Foundation
import Darwin

extension Dictionary where Key == String, Value == Any {
    func text(_ key: String, _ fallback: String = "") -> String {
        if let string = self[key] as? String { return string }
        if let number = self[key] as? Int { return String(number) }
        return fallback
    }
}

func validIPv4(_ text: String) -> Bool {
    var address = in_addr()
    guard !text.contains("\0"), inet_pton(AF_INET, text, &address) == 1 else { return false }
    let first = UInt32(bigEndian: address.s_addr) >> 24
    return first > 0 && first != 127 && first < 224
}

func validMAC(_ text: String) -> Bool {
    let compact = text.filter { !":-".contains($0) }
    return compact.count == 12 && compact.allSatisfy(\.isHexDigit) &&
        compact != "000000000000" && compact.uppercased() != "FFFFFFFFFFFF"
}

func normalizedAuth(_ text: String) -> String {
    let token = text.uppercased().filter { $0.isLetter || $0.isNumber }
    switch token {
    case "NONE", "OPEN": return "OPEN"
    case "WEP", "SHARED": return "SHARED"
    case "WPAPSK", "WPA": return "WPAPSK"
    case "WPA2PSK", "WPA2", "WPAWPA2PSK", "WPAWPA2", "WPAPSKWPA2PSK": return "WPA2PSK"
    default: return token
    }
}

/// Validate the entire plan before opening a port. Never store a passphrase in the
/// snapshot returned to the UI, even when the device can echo it.
struct WiFiPlan {
    let values: [(String, String)]
    var expected: [String: String] {
        Dictionary(uniqueKeysWithValues: values.filter { !$0.0.contains("password") })
    }

    init(_ body: Object, ap: Bool) throws {
        let ssid = body.text("ssid")
        let password = body.text("password")
        guard !ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Issue("Indiquez le nom du réseau Wi-Fi.") }
        try Printer.validateText(ssid, label: "Le nom du réseau", limit: 32)
        let auth = body.text("auth", ap && password.isEmpty ? "OPEN" : "WPA2PSK").uppercased()
        let modes = ap ? ["OPEN", "WPA2PSK"] : ["OPEN", "SHARED", "WPAPSK", "WPA2PSK"]
        guard modes.contains(auth) else { throw Issue("Sécurité Wi-Fi non prise en charge.") }
        if auth != "OPEN" {
            try Printer.validateText(password, label: "Le mot de passe", limit: 64)
            let hex = password.allSatisfy(\.isHexDigit)
            if auth == "SHARED" {
                guard [5, 13].contains(password.count) || (hex && [10, 26].contains(password.count))
                else { throw Issue("La clé WEP doit avoir 5 ou 13 caractères, ou 10 ou 26 chiffres hexadécimaux.") }
            } else {
                guard (8...63).contains(password.count) || (password.count == 64 && hex)
                else { throw Issue("Utilisez 8 à 63 caractères, ou une clé de 64 chiffres hexadécimaux.") }
            }
        }
        let prefix = ap ? "wifi_ap_" : "wifi_sta_"
        var settings = [("wifi_mode", ap ? "2" : "1"), (prefix + "name", ssid)]
        if ap {
            let ip = body.text("ip_ap", "192.168.1.1")
            guard validIPv4(ip) else { throw Issue("Adresse IP du point d’accès invalide.") }
            guard let channel = Int(body.text("channel", "6")), (1...11).contains(channel)
            else { throw Issue("Choisissez un canal de 1 à 11.") }
            settings += [("wifi_ap_ip", ip), ("wifi_ap_channel", String(channel)), ("wifi_ap_auth", auth)]
        } else {
            let ip = body.text("static_ip").trimmingCharacters(in: .whitespacesAndNewlines)
            settings.append(("wifi_dhcp", ip.isEmpty ? "enable" : "disable"))
            if !ip.isEmpty {
                guard validIPv4(ip) else { throw Issue("Adresse IP fixe invalide.") }
                settings.append(("wifi_sta_ip", ip))
                let gateway = body.text("gateway").trimmingCharacters(in: .whitespacesAndNewlines)
                let mask = body.text("netmask").trimmingCharacters(in: .whitespacesAndNewlines)
                var subnet = in_addr()
                guard validIPv4(gateway), !mask.contains("\0"), inet_pton(AF_INET, mask, &subnet) == 1
                else { throw Issue("Renseignez une passerelle et un masque IPv4 valides.") }
                let hosts = ~UInt32(bigEndian: subnet.s_addr)
                guard hosts >= 3, hosts < UInt32.max, hosts & (hosts &+ 1) == 0 else { throw Issue("Masque de sous-réseau invalide.") }
                let local = UInt32(bigEndian: inet_addr(ip)), router = UInt32(bigEndian: inet_addr(gateway))
                guard local != router, local & ~hosts == router & ~hosts,
                      [local, router].allSatisfy({ $0 & hosts != 0 && $0 & hosts != hosts })
                else { throw Issue("L’adresse fixe et la passerelle doivent être distinctes et dans le même sous-réseau.") }
                settings += [("wifi_gatew", gateway), ("wifi_netmask", mask)]
            }
            let encryption = auth == "OPEN" ? "NONE" : auth == "SHARED" ? "WEP" : body.text("encry", "AES").uppercased()
            guard ["NONE", "WEP", "AES", "TKIP"].contains(encryption),
                  !auth.hasPrefix("WPA") || ["AES", "TKIP"].contains(encryption)
            else { throw Issue("Chiffrement Wi-Fi non pris en charge.") }
            settings += [("wifi_sta_auth", auth), ("wifi_sta_encry", encryption)]
            if auth == "SHARED" {
                let key = body.text("wep_keyid", "1")
                guard ["1", "2", "3", "4"].contains(key) else { throw Issue("Indice de clé WEP invalide.") }
                settings.append(("wifi_wep_keyid", key))
            }
        }
        if auth != "OPEN" { settings.append((prefix + "password", password)) }
        values = settings
    }

    static func matches(_ name: String, _ expected: String, _ actual: String) -> Bool {
        if name.hasSuffix("_auth") { return normalizedAuth(actual) == normalizedAuth(expected) }
        if name.hasSuffix("_name") { return actual.utf8.elementsEqual(expected.utf8) }
        return actual.caseInsensitiveCompare(expected) == .orderedSame
    }
}

extension Printer {
    func interfaceMode() throws -> String {
        let value = try setting("switch_wifi_eth", timeout: 0.75).lowercased()
        return ["eth", "wifi"].contains(value) ? value : ""
    }

    func readWiFi() throws -> Bool {
        let answer = try action("wifi_read_params")
        if answer.isEmpty { return false }
        guard Self.isOK(answer) else { throw Issue("L’imprimante refuse la lecture du module Wi-Fi. Vérifiez son interface active.", "module") }
        return true
    }

    func setting(_ name: String, timeout: Double = 0.7, readback: Bool = false) throws -> String {
        let reply = try get(name, timeout: timeout)
        // Do not trim real SSIDs, which may contain leading and trailing spaces.
        if name.hasSuffix("_name") { return reply }
        let value = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["-", "?"].contains(value) { return "" }
        // A failed readback is not a write-only channel.
        if !readback && ["OK", "ERROR", "FAIL", "NG"].contains(value.uppercased()) { return "" }
        return value
    }

    func snapshot(usb: USBDevice?, extended: Bool = false) throws -> Object {
        let responsive = try alive()
        let active = try interfaceMode()
        var raw: [String: String] = ["switch_wifi_eth": active]
        raw["serial_no"] = try setting("serial_no", timeout: 0.8)
        let readOK: Bool
        do {
            readOK = try readWiFi()
        } catch let error as Issue where error.code == "module" {
            // Keep USB diagnostics and the Ethernet switch usable even if the
            // Wi-Fi module has not finished starting or is not fitted.
            readOK = false
        }
        raw["wifi_mac"] = try setting("wifi_mac")
        raw["wifi_mode"] = try setting("wifi_mode")
        let mac = raw["wifi_mac"] ?? ""
        let knownMode = ["1", "2"].contains(raw["wifi_mode"] ?? "")
        let module = validMAC(mac) || (active == "wifi" && readOK && knownMode)
        if !responsive && !readOK && active.isEmpty && !module && !knownMode && raw["serial_no"]?.isEmpty != false {
            throw Issue("Aucune réponse de l’imprimante. Vérifiez l’alimentation et la connexion.", "timeout")
        }
        var keys = [String]()
        if active != "eth" && (readOK || module || extended) {
            if extended || raw["wifi_mode"] == "1" {
                raw["wifi_dhcp"] = try setting("wifi_dhcp")
                raw["wifi_sta_auth"] = try setting("wifi_sta_auth")
                keys += ["wifi_sta_name", "wifi_sta_encry", "wifi_sta_ip"]
                if extended || raw["wifi_dhcp"] == "disable" { keys += ["wifi_gatew", "wifi_netmask"] }
                if normalizedAuth(raw["wifi_sta_auth"] ?? "") == "SHARED" { keys.append("wifi_wep_keyid") }
            }
            if extended || raw["wifi_mode"] == "2" {
                keys += ["wifi_ap_name", "wifi_ap_ip", "wifi_ap_auth", "wifi_ap_channel"]
            }
        }
        if extended {
            keys += ["model", "version", "wifi_version", "eth_dhcp", "eth_ip", "eth_mask", "eth_gateway", "eth_mac"]
        }
        for key in keys { raw[key] = try setting(key) }
        let mode = active == "eth" || !readOK ? "" : ["1": "client", "2": "ap"][raw["wifi_mode"] ?? ""] ?? ""
        let ip = raw[mode == "client" ? "wifi_sta_ip" : "wifi_ap_ip"] ?? ""
        let name = raw[mode == "client" ? "wifi_sta_name" : "wifi_ap_name"] ?? ""
        let deviceSerial = raw["serial_no"] ?? ""
        return ["raw": raw, "via": transport.description, "alive": true, "escpos_responsive": responsive, "interface": active,
                "model": usb?.model ?? raw["model"] ?? "", "readOK": readOK,
                "serial": deviceSerial.isEmpty ? (usb?.serial ?? "") : deviceSerial,
                "wifi_module": module, "auth": normalizedAuth(raw["wifi_sta_auth"] ?? ""),
                "wifi_mac": validMAC(mac) ? mac : "", "mode": mode,
                "ssid": mode.isEmpty ? "" : name, "ip": !mode.isEmpty && validIPv4(ip) ? ip : "",
                "eth_ip": raw["eth_ip"] ?? "", "eth_mac": raw["eth_mac"] ?? ""]
    }

    static func networks(_ bytes: [UInt8]) -> [Object] {
        let text = decode(bytes)
        var found: [Object] = []
        var seen = Set<String>()
        for line in text.components(separatedBy: CharacterSet(charactersIn: "\r\n\0")) {
            let columns = line.components(separatedBy: "\t")
            guard columns.count >= 3 else { continue }
            let name = columns[1], auth = columns[2].trimmingCharacters(in: .whitespaces)
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty, name.utf8.count <= 32,
                  seen.insert(name + "\0" + normalizedAuth(auth)).inserted else { continue }
            found.append(["ssid": name, "auth": auth, "security": normalizedAuth(auth),
                          "extra": columns.dropFirst(3).joined(separator: " ")])
        }
        return found
    }

    func scan() throws -> [Object] {
        guard try interfaceMode() != "eth" else { throw Issue("Activez le Wi-Fi de l’imprimante avant la recherche.", "ethernet") }
        try send("do", "wifi_scan")
        let data = try collect(timeout: 16, idle: 1.2, scan: true)
        if data.isEmpty { throw Issue("La recherche Wi-Fi n’a pas répondu. Essayez la saisie manuelle.", "scan") }
        let networks = Self.networks(data)
        if networks.isEmpty && Self.decode(data).uppercased().contains("ERROR") {
            throw Issue("Le module n’a pas pu rechercher les réseaux. Saisissez le nom manuellement.", "module")
        }
        return networks
    }
}
