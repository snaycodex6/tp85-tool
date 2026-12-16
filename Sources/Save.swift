import Foundation

/// A pending result is not proof of persistence. After a restart a fresh USB
/// connection must read the device's settings again and compare them.
extension Printer {
    private func restartable(_ operation: () throws -> String) throws -> String {
        do { return try operation() }
        catch let issue as Issue where ["absent", "disconnected"].contains(issue.code) {
            // A restart may close the port immediately after a complete write.
            return ""
        }
    }

    func switchInterface(to target: String) throws -> Object {
        guard ["eth", "wifi"].contains(target) else { throw Issue("Interface inconnue.") }
        let current = try interfaceMode()
        guard !current.isEmpty else { throw Issue("Cette imprimante ne propose pas de sélecteur Ethernet / Wi-Fi.", "module") }
        guard current != target else { return ["pending": false, "interface": current] }
        try send("setval", "switch_wifi_eth", target)
        do {
            let reply = try response(timeout: 1.4)
            guard reply.isEmpty || Self.isOK(reply) else { throw Issue("L’imprimante a refusé le changement d’interface.", "refused") }
            // The TP85H switch is separate from wifi_update_params. This is a soft
            // restart, never a reset of saved settings.
            let reset = try action("reset_printer", timeout: 1.4)
            guard reset.isEmpty || Self.isOK(reset) else { throw Issue("L’imprimante a refusé le redémarrage.", "refused") }
        } catch let error as Issue where ["absent", "disconnected"].contains(error.code) {
            // Some versions restart as soon as the switch has been written.
        }
        return ["pending": true, "interface": target]
    }

    func apply(_ plan: WiFiPlan, beforeWrite: () throws -> Void = {}) throws -> Object {
        let interface = try interfaceMode()
        guard interface != "eth" else {
            throw Issue("L’interface Ethernet est encore active. Activez le Wi-Fi par USB.", "ethernet")
        }
        let loaded = try readWiFi()
        if !loaded || interface.isEmpty {
            let mac = try setting("wifi_mac", timeout: 1)
            let mode = try setting("wifi_mode", timeout: 1)
            guard validMAC(mac), ["1", "2"].contains(mode) else {
                throw Issue("Le module Wi-Fi ne répond pas. Aucun réglage envoyé.", "module")
            }
        }
        var expected = plan.expected
        if interface == "wifi" { expected["switch_wifi_eth"] = "wifi" }
        try beforeWrite()
        for (name, value) in plan.values {
            try send("setval", name, value)
            let response = try self.response(timeout: name == "wifi_ap_channel" ? 0.6 : 1.8)
            if Self.isOK(response) { continue }
            guard response.isEmpty else {
                throw Issue("L’imprimante a refusé le paramètre \(name). Enregistrement interrompu.", "refused")
            }
            // A few firmwares do not acknowledge every setval. Compare non-secret
            // fields before committing. Never fetch the printer's stored passphrase.
            if name.contains("password") {
                throw Issue("Le module n’a pas confirmé le mot de passe. Enregistrement interrompu.", "unconfirmed")
            }
            let actual = try setting(name, timeout: 1, readback: true)
            if WiFiPlan.matches(name, value, actual) { continue }
            if name == "wifi_ap_channel" && actual.isEmpty {
                // Older AP firmware is write-only for this field. Surface this to the user.
                continue
            }
            throw Issue("Le paramètre \(name) n’a pas été confirmé. Enregistrement interrompu.", "unconfirmed")
        }
        try send("do", "wifi_update_params")
        let answer = try restartable { try response(timeout: 9.0) }
        guard answer.isEmpty || Self.isOK(answer) else { throw Issue("L’imprimante a refusé l’enregistrement des paramètres Wi-Fi.", "refused") }
        return ["pending": true, "acknowledged": Self.isOK(answer), "expected": expected]
    }

    static func verify(_ snapshot: Object, expected: [String: String]) throws -> Object {
        guard let raw = snapshot["raw"] as? [String: String],
              let mode = expected["wifi_mode"], ["1", "2"].contains(mode)
        else { throw Issue("Vérification impossible. Relisez la configuration.") }
        let keys = mode == "1" ? ["wifi_sta_name", "wifi_sta_auth", "wifi_dhcp"] : ["wifi_ap_name", "wifi_ap_auth", "wifi_ap_ip"]
        guard keys.allSatisfy({ expected[$0]?.isEmpty == false }) else { throw Issue("Réglages à contrôler incomplets.") }
        var fields = expected
        // The TP85H can send just a terminator even for WPA2. A timeout,
        // a refusal or a different cipher must still fail verification.
        let personal = ["WPAPSK", "WPA2PSK"].contains(fields["wifi_sta_auth"] ?? "") &&
            ["AES", "TKIP"].contains(fields["wifi_sta_encry"] ?? "") && snapshot["cipher_unreported"] as? Bool == true
        if mode == "1", fields["wifi_sta_auth"] == "OPEN" || personal, (raw["wifi_sta_encry"] ?? "").isEmpty {
            fields.removeValue(forKey: "wifi_sta_encry")
        }
        let missing = fields.keys.filter { (raw[$0] ?? "").isEmpty }.sorted()
        let mismatched = fields.keys.filter {
            guard let actual = raw[$0], !actual.isEmpty else { return false }
            return !WiFiPlan.matches($0, expected[$0] ?? "", actual)
        }.sorted()
        let verified = missing.isEmpty && mismatched.isEmpty && snapshot.text("interface") != "eth" &&
            snapshot["readOK"] as? Bool == true
        return ["verified": verified, "missing": missing, "mismatched": mismatched]
    }
}
