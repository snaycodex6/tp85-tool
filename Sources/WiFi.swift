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
    guard text.utf8.allSatisfy({ $0 < 128 }) else { return false }
    let separator: Character = text.contains(":") ? ":" : "-"
    let parts = text.split(separator: separator, omittingEmptySubsequences: false)
    guard parts.count == 1 || (parts.count == 6 && parts.allSatisfy({ $0.count == 2 })) else { return false }
    let compact = parts.joined()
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
            let ip = body.text("ip_ap", "192.168.1.1").trimmingCharacters(in: .whitespacesAndNewlines)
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

    func readWiFi(timeout: Double = 9) throws -> Bool {
        let answer = try action("wifi_read_params", timeout: timeout)
        if answer.isEmpty { return false }
        guard Self.isOK(answer) else { throw Issue("L’imprimante refuse la lecture du module Wi-Fi. Vérifiez son interface active.", "module") }
        return true
    }

    func setting(_ name: String, timeout: Double = 0.7, readback: Bool = false) throws -> String {
        let reply = try get(name, timeout: timeout)
        return Self.settingValue(name, reply, readback: readback)
    }

    private static func settingValue(_ name: String, _ reply: String, readback: Bool = false) -> String {
        // Do not trim real SSIDs, which may contain leading and trailing spaces.
        if name.hasSuffix("_name") { return reply }
        let value = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["-", "?"].contains(value) { return "" }
        // A failed readback is not a write-only channel.
        if !readback && ["OK", "ERROR", "FAIL", "NG"].contains(value.uppercased()) { return "" }
        return value
    }

    func snapshot(usb: USBDevice?, extended: Bool = false, verifying: Bool = false, links: Bool = false) throws -> Object {
        let responsive = try alive()
        let active = try interfaceMode()
        var raw: [String: String] = ["switch_wifi_eth": active]
        raw["serial_no"] = try setting("serial_no", timeout: 0.8)
        let readOK: Bool
        do {
            readOK = try readWiFi(timeout: verifying ? 4 : 9)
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
        if active != "eth" && (readOK || (!verifying && module) || extended) {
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
        if extended { keys += ["model", "version", "wifi_version"] }
        if active == "eth" || extended {
            keys += ["eth_dhcp", "eth_ip", "eth_mask", "eth_gateway", "eth_mac"]
        }
        var emptyCipher = false
        for key in keys {
            if key == "wifi_sta_encry" {
                try send("getval", key)
                let packet = try responsePacket(timeout: 0.7)
                emptyCipher = packet.emptyValue
                raw[key] = Self.settingValue(key, packet.text)
            } else { raw[key] = try setting(key) }
        }
        if (extended || links) && (!verifying || readOK) {
            // A Bluetooth name alone says nothing about an active connection.
            raw["bt_name"] = try setting("bt_name", timeout: 0.25)
            raw["bt_status"] = try setting("bt_status", timeout: 0.25)
            if raw["bt_status"] == "" { raw["bt_connected"] = try setting("bt_connected", timeout: 0.25) }
        }
        let mode = active == "eth" || !readOK ? "" : ["1": "client", "2": "ap"][raw["wifi_mode"] ?? ""] ?? ""
        let ip = raw[mode == "client" ? "wifi_sta_ip" : "wifi_ap_ip"] ?? ""
        let name = raw[mode == "client" ? "wifi_sta_name" : "wifi_ap_name"] ?? ""
        let deviceSerial = raw["serial_no"] ?? ""
        let ethernetIP = raw["eth_ip"] ?? "", ethernetMAC = raw["eth_mac"] ?? ""
        let gateway = raw["eth_gateway"] ?? ""
        let id = links && usb != nil && mode == "client" && validIPv4(ip) ? try escposSerial() : ""
        return ["raw": raw, "via": transport.description, "alive": true, "escpos_responsive": responsive, "interface": active,
                "escpos_serial": id,
                "model": usb?.model ?? raw["model"] ?? "", "readOK": readOK,
                "serial": deviceSerial.isEmpty ? (usb?.serial ?? "") : deviceSerial,
                "wifi_module": module, "auth": normalizedAuth(raw["wifi_sta_auth"] ?? ""), "cipher_unreported": emptyCipher,
                "wifi_mac": validMAC(mac) ? mac : "", "mode": mode,
                "ssid": mode.isEmpty ? "" : name, "ip": !mode.isEmpty && validIPv4(ip) ? ip : "",
                "eth_ip": validIPv4(ethernetIP) ? ethernetIP : "",
                "eth_mac": validMAC(ethernetMAC) ? ethernetMAC : "",
                "eth_gateway": validIPv4(gateway) ? gateway : "",
                "eth_dhcp": raw["eth_dhcp"] ?? "", "eth_mask": raw["eth_mask"] ?? ""]
    }

    // Scan labels often combine authentication and cipher. Keep the write and
    // readback allowlists separate, and never infer PSK from an arbitrary prefix.
    private static func scanAuth(_ value: String) -> String {
        var token = normalizedAuth(value.uppercased().replacingOccurrences(of: "[ESS]", with: "")
            .replacingOccurrences(of: "[WPS]", with: ""))
        for suffix in ["TKIPAES", "AESTKIP", "TKIPCCMP", "CCMPTKIP", "CCMP", "AES", "TKIP"] where token.hasSuffix(suffix) {
            token.removeLast(suffix.count)
            break
        }
        switch token {
        case "OPENNONE": return "OPEN"
        case "OPENWEP": return "SHARED"
        case "WPAPERSONAL": return "WPAPSK"
        case "WPA2PERSONAL", "WPAWPA2PERSONAL", "WPA2WPA3", "WPA2WPA3PERSONAL", "WPA2WPA3PSK",
             "WPA2PSKWPA3SAE", "WPA2PSKSAE", "WPA2WPA3PSKSAE", "WPA1PSKWPA2PSK",
             "WPA2PSKWPA3PSK", "WPA2PSKWPA3": return "WPA2PSK"
        default: return normalizedAuth(token)
        }
    }

    static func scanRow(_ line: String) -> [String: String]? {
        guard !line.isEmpty, line.utf8.count <= 1024 else { return nil }
        let delimiter: Character
        if line.contains("\t") { delimiter = "\t" }
        else if let other = line.first(where: { ",;|".contains($0) }) { delimiter = other }
        else { return nil }
        var columns = line.split(separator: delimiter, omittingEmptySubsequences: false).map(String.init)
        guard columns.count >= 2 else { return nil }
        func securityColumn(_ value: String) -> Bool {
            let token = scanAuth(value)
            return ["WPA", "OPEN", "SHARED", "WEP", "OWE"].contains(where: token.hasPrefix)
        }
        // Quoted names may contain the delimiter. Bare tab-separated names
        // retain all spaces, including leading and trailing spaces.
        // Detect indexing first, unquote the SSID column, then check MAC/signal shift.
        let unquotedOpenWithCipher = columns.count > 2 && scanAuth(columns[1]) == "OPEN" &&
            ["NONE", "WEP"].contains(columns[2].trimmingCharacters(in: .whitespaces).uppercased()) &&
            Int(columns[0]) == nil && !validMAC(columns[0])
        let preAddressOrSignal = columns.count > 3 && securityColumn(columns[3]) &&
            (validMAC(columns[2]) || Int(columns[2]) != nil)
        let indexed = columns.count > 2 && !unquotedOpenWithCipher &&
            (preAddressOrSignal || securityColumn(columns[2]) || !securityColumn(columns[1]))
        let index = indexed ? 1 : 0
        guard columns.count > index + 1 else { return nil }
        if delimiter != "\t" && columns[index].hasPrefix("\"") {
            guard let end = columns.indices.first(where: { $0 >= index && columns[$0].hasSuffix("\"") &&
                ($0 > index || columns[$0].count > 1) }),
                  end + 1 < columns.count else { return nil }
            let quoted = columns[index...end].joined(separator: String(delimiter))
            columns.replaceSubrange(index...end, with: [String(quoted.dropFirst().dropLast())])
        }
        let addressOrSignal = columns.count > index + 2 && securityColumn(columns[index + 2]) &&
            (validMAC(columns[index + 1]) || Int(columns[index + 1]) != nil)
        let name = columns[index]
        let authIndex = index + 1 + (addressOrSignal ? 1 : 0)
        guard authIndex < columns.count else { return nil }
        let auth = columns[authIndex].trimmingCharacters(in: .whitespaces)
        var security = scanAuth(auth)
        if security == "OPEN", columns.count > authIndex + 1,
           columns[authIndex + 1].trimmingCharacters(in: .whitespaces).uppercased() == "WEP" {
            security = "SHARED"
        }
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, name.utf8.count <= 32,
              !security.isEmpty, !["SSID", "AUTH", "AUTHMODE", "SECURITY", "AUTHENTICATION"].contains(security),
              !columns.prefix(2).contains(where: { $0.trimmingCharacters(in: .whitespaces).uppercased() == "SSID" }) || securityColumn(auth),
              (indexed && delimiter == "\t") || securityColumn(auth)
        else { return nil }
        return ["ssid": name, "auth": auth, "security": security, "extra": columns.dropFirst(authIndex + 1).joined(separator: " ")]
    }

    static func scanFailure(_ line: String) -> Bool {
        ["ERROR", "FAIL", "NG"].contains(line.trimmingCharacters(in: .whitespaces).uppercased())
    }

    static func networks(_ bytes: [UInt8]) -> [Object] {
        var found: [Object] = []
        var seen = Set<String>()
        for line in bytes.split(whereSeparator: { $0 == 0 || $0 == 13 || $0 == 10 }) {
            guard let row = scanRow(decode(Array(line))), let name = row["ssid"], let security = row["security"],
                  seen.insert(name + "\0" + security).inserted else { continue }
            found.append(row)
        }
        return found
    }

    func scan() throws -> [Object] {
        guard try interfaceMode() != "eth" else { throw Issue("Activez le Wi-Fi de l’imprimante avant la recherche.", "ethernet") }
        try send("do", "wifi_scan")
        let data = try collect(timeout: 16, idle: 1.2, scan: true)
        if data.isEmpty { throw Issue("L’imprimante n’a pas répondu à la recherche Wi-Fi.", "scan") }
        let networks = Self.networks(data)
        if networks.isEmpty && Self.decode(data).components(separatedBy: CharacterSet(charactersIn: "\r\n\0")).contains(where: Self.scanFailure) {
            throw Issue("Le module Wi-Fi a refusé la recherche.", "module")
        }
        return networks
    }
}
