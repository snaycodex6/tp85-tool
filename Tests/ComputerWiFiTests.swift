import Foundation
import CoreWLAN

private func profile(_ security: CWSecurity = .wpa2Personal, name: String = "  Boutique  ") throws -> ActiveWiFi {
    try ActiveWiFi(bytes: Data(name.utf8), security: security, interface: "simulation")
}

private final class SharingFixture {
    let mock = Mock()
    var available = [device]
    var network: ActiveWiFi
    var radios = [WiFiRadio]()
    var scans = 0
    var granted = true, active = true
    var seconds = 0, reads = 0, keys = 0, confirmations = 0, access = 0, opens = 0
    var guardStates = [Bool]()
    var key: String? = "simulation-123"
    var onConfirm: () -> Void = {}
    var onAccess: () -> Void = {}
    var onRead: () throws -> Void = {}
    var onPermission: () -> Bool = { false }
    init(_ security: CWSecurity = .wpa2Personal) throws { network = try profile(security) }

    lazy var bridge = ComputerWiFi(current: { [unowned self] _ in
        reads += 1
        try onRead()
        return network
    }, nearby: { [unowned self] in
        scans += 1
        return radios
    }, password: { [unowned self] requested in
        guard requested == network else { return nil }
        keys += 1
        onAccess()
        return key
    })

    func run(_ metadata: Object? = nil, overrides: Object = [:]) -> Object {
        let service = Service(clock: mock.timing, devices: { self.available }, open: { request, selected in
            self.opens += 1
            try check(request.text("mode") == "usb" && selected?.id == device.id)
            return self.mock
        })
        let window = ComputerWiFi.Window(generation: 1, elapsed: { .seconds(self.seconds) },
            valid: { self.active }, requestAccess: { self.access += 1; return self.onPermission() },
            confirm: { network, selected in
                self.confirmations += 1
                self.onConfirm()
                return self.granted && selected.id == device.id && network == self.network
            }, writing: { self.guardStates.append($0); return true })
        var request: Object = ["mode": "usb", "usb_id": device.id, "session": device.session, "verbose": true,
                               "action": metadata == nil ? "computer_wifi_preview" : "computer_wifi_apply"]
        request.merge(metadata ?? [:]) { _, rhs in rhs }
        request.merge(overrides) { _, rhs in rhs }
        return bridge.run(request, service: service, window: window)
    }
}

func computerWiFiTests() {
    test("Partage Mac : clé du réseau confirmé dans le trousseau utilisateur ou système simulé") {
        let network = try SharingFixture().network
        for system in [false, true] {
            var domains = [CWKeychainDomain](), checks = 0, correctSSID = true
            let key = try ComputerWiFi.savedPassword(for: network, recheck: { checks += 1 }) { domain, ssid in
                domains.append(domain)
                if ssid != Data(network.ssid.utf8) { correctSSID = false }
                if system && domain == .user { return (errSecItemNotFound, nil) }
                return (errSecSuccess, "fake-key-only")
            }
            try check(key == "fake-key-only" && correctSSID && checks == (system ? 1 : 0))
            try check(domains == (system ? [.user, .system] : [.user]))
        }
    }
    test("Partage Mac : aucun autre trousseau après refus, annulation ou changement de réseau") {
        let network = try SharingFixture().network
        for (status, code) in [(errSecAuthFailed, "wifi_key"), (errSecUserCanceled, "cancelled"),
                               (errSecInteractionNotAllowed, "wifi_key"), (errSecItemNotFound, "wifi_changed")] {
            var calls = 0
            try rejects(code) {
                _ = try ComputerWiFi.savedPassword(for: network, recheck: { throw Issue("Changement", "wifi_changed") }) { _, _ in
                    calls += 1
                    return (status, nil)
                }
            }
            try check(calls == 1)
        }
        try rejects("wifi_key") {
            _ = try ComputerWiFi.savedPassword(for: network, recheck: {}) { _, _ in (errSecItemNotFound, nil) }
        }
    }
    test("Partage Mac : aucune invite de localisation à partir de 45 secondes") {
        var ms = 44999, calls = 0
        let deadline = SharingDeadline(elapsed: { .milliseconds(ms) })
        try check(deadline.startPermission { calls += 1 })
        for time in [45000, 60000, 60001] {
            ms = time
            try check(!deadline.startPermission { calls += 1 })
        }
        try check(calls == 1)
    }
    test("Partage Mac : fenêtre masquée ou écriture concurrente pendant les dialogues") {
        for hide in [true, false] {
            var visible = true, writing = false, ms = 0
            let valid = { visible && !writing }
            let invalidate = { visible = !hide; writing = !hide }
            let deadline = SharingDeadline(elapsed: { .milliseconds(ms) }, sleep: { ms += $0; invalidate() })
            try check(!deadline.permission { !valid() ? false : (ms > 0 ? true : nil) } && ms == 100)
            visible = true
            writing = false
            var aborted = false
            let allowed = deadline.confirm(pageValid: valid) { stillValid in
                invalidate()
                aborted = !stillValid()
                return true
            }
            try check(aborted && !allowed)
        }
    }
    test("Partage Mac : dernière vérification de disponibilité dans le délai local") {
        var ms = 0, last = -1
        let deadline = SharingDeadline(elapsed: { .milliseconds(ms) }, sleep: { ms += $0 })
        try check(deadline.foreground { ms >= 385 ? true : nil } && ms <= 400)
        ms = 0
        try check(deadline.permission { ms >= 29950 ? true : nil } && ms <= 30000)
        ms = 0
        try check(!deadline.foreground { last = ms; return nil } && last == ms && ms <= 400)
        ms = 0
        try check(!deadline.permission { last = ms; return nil } && last == ms && ms <= 30000)
    }
    test("Partage Mac : confirmation limitée à la page d’origine et à 45 secondes") {
        var time = 45, generation = 1, attached = true, openings = 0, aborted = false
        let deadline = SharingDeadline(elapsed: { .seconds(time) })
        let valid = { generation == 1 && attached }
        try check(!deadline.confirm(pageValid: valid) { _ in openings += 1; return true })
        try check(openings == 0)
        time = 0
        try check(deadline.confirm(pageValid: valid) { stillValid in stillValid() })
        for change in ["navigation", "detach", "timeout"] {
            generation = 1
            attached = true
            let accepted = deadline.confirm(pageValid: valid) { stillValid in
                if change == "navigation" { generation += 1 }
                if change == "detach" { attached = false }
                if change == "timeout" { time = 45 }
                aborted = !stillValid()
                return true
            }
            try check(aborted && !accepted)
        }
    }
    test("Partage Mac : retour du premier plan, perte durable, navigation et délai global") {
        var ms = 0
        let deadline = SharingDeadline(elapsed: { .milliseconds(ms) }, sleep: { ms += $0 })
        try check(deadline.foreground { ms >= 275 ? true : nil } && ms == 275)
        ms = 0
        try check(!deadline.foreground { nil } && ms == 399)
        ms = 0
        try check(!deadline.foreground { ms == 0 ? nil : false } && ms == 25)
        ms = 59991
        try check(!deadline.foreground { ms >= 60000 ? true : nil } && ms == 59999)
    }
    test("Partage Mac : admission unique pendant la préparation et l’écriture") {
        var host = SharingHost()
        try check(!host.admit(otherWrite: true) && host.admit(otherWrite: false))
        try check(!host.admit(otherWrite: false) && !host.writing)
        host.finish()
        try check(host.admit(otherWrite: false) && !host.beginWrite(otherWrite: true))
        try check(host.beginWrite(otherWrite: false) && host.writing)
        try check(!host.admit(otherWrite: false) && !host.beginWrite(otherWrite: false))
        host.endWrite()
        try check(!host.writing && !host.admit(otherWrite: false))
        host.finish()
        try check(host.admit(otherWrite: false))
    }
    test("Partage Mac : abandon immédiat de l’autorisation sur page invalidée") {
        var ms = 0
        let deadline = SharingDeadline(elapsed: { .milliseconds(ms) }, sleep: { ms += $0 })
        try check(!deadline.permission { ms == 0 ? nil : false } && ms == 100)
        ms = 0
        try check(deadline.permission { ms >= 200 ? true : nil } && ms == 200)
        ms = 0
        try check(!deadline.permission { nil } && ms == 29999)
        ms = 44990
        try check(!deadline.permission { nil } && ms == 44999)
    }

    test("Partage Mac : compatibilité, préservation des octets et refus des profils inconnus") {
        for security in [CWSecurity.WEP, .dynamicWEP, .OWE, .oweTransition, .enterprise, .wpaEnterprise,
                         .wpaEnterpriseMixed, .wpa2Enterprise, .wpa3Enterprise] {
            try rejects("computer_wifi") { _ = try profile(security) }
        }
        for name in ["", " ", "é", "a\0b", "a\"b", String(repeating: "a", count: 33)] {
            try rejects("computer_wifi") { _ = try profile(name: name) }
        }
        try check(try profile(.wpaPersonal, name: "a").encry == "TKIP")
        try check(try profile(.wpa3Transition, name: String(repeating: "z", count: 32)).auth == "WPA2PSK")
    }
    test("Partage Mac : profil personnel générique et accord explicite WPA2") {
        let f = try SharingFixture(.personal)
        let preview = try data(f.run())
        try check(f.network.confirmWPA2 && preview["confirmWPA2"] as? Bool == true)
        try check(preview.text("auth") == "WPA2PSK" && preview.text("encry") == "AES")
        f.granted = false
        _ = try data(f.run(f.network.metadata), "cancelled")
        try check(f.keys == 0 && f.mock.writes.isEmpty)
        f.granted = true
        _ = try data(f.run())
        _ = try data(f.run(f.network.metadata))
        try check(f.keys == 1 && f.mock.saved["wifi_sta_auth"] == "WPA2PSK" && f.mock.saved["wifi_sta_encry"] == "AES")
    }
    test("Partage Mac : contrôle du nom exact, de la sécurité, de l’interface et de la borne") {
        let bytes = Data("  Boutique  ".utf8), id = "02:00:00:00:00:AA"
        let wifi = try ActiveWiFi(bytes: bytes, security: .personal, interface: "simulation", bssid: id)
        try check(wifi.sameAssociation(bytes, interface: "simulation", security: .personal, bssid: id.lowercased()))
        try check(!wifi.sameAssociation(bytes, interface: "simulation", security: .wpa2Personal, bssid: id))
        try check(!wifi.sameAssociation(bytes, interface: "autre", security: .personal, bssid: id))
        try check(!wifi.sameAssociation(bytes, interface: "simulation", security: .personal, bssid: nil))
        try check(!wifi.sameAssociation(bytes, interface: "simulation", security: .personal, bssid: "02:00:00:00:00:BB"))
        try check(!wifi.sameAssociation(Data("Boutique".utf8), interface: "simulation", security: .personal, bssid: id))
    }
    test("Partage Mac : WPA2 annoncé par la borne active malgré le mode négocié") {
        let bytes = Data("  Boutique  ".utf8), id = "02:00:00:00:00:AB"
        for security in [CWSecurity.wpa3Personal, .personal, .unknown] {
            for modes: Set<CWSecurity> in [[.wpa3Transition], [.wpa2Personal, .wpa3Personal]] {
                let radio = WiFiRadio(bytes: bytes, bssid: id.lowercased(), security: modes, band2GHz: false)
                let f = try SharingFixture()
                f.network = try ActiveWiFi(bytes: bytes, security: security, interface: "simulation", bssid: id, radios: [radio])
                let preview = try data(f.run())
                try check(!f.network.confirmWPA2 && preview as? [String: String] == ["ssid": "  Boutique  ", "auth": "WPA2PSK", "encry": "AES"])
                _ = try data(f.run(preview))
                try check(f.keys == 1 && f.confirmations == 1 && f.mock.saved["wifi_sta_auth"] == "WPA2PSK")
            }
        }
    }
    test("Partage Mac : pas de clé pour WPA3 seul, borne homonyme ou sécurité ambiguë") {
        let bytes = Data("Cafe".utf8), id = "02:00:00:00:00:01"
        for radio in [
            WiFiRadio(bytes: bytes, bssid: id, security: [.wpa3Personal], band2GHz: false),
            WiFiRadio(bytes: bytes, bssid: id, security: [.enterprise, .wpa2Personal], band2GHz: true),
            WiFiRadio(bytes: bytes, bssid: nil, security: [.wpa2Personal], band2GHz: true),
            WiFiRadio(bytes: bytes, bssid: "02:00:00:00:00:02", security: [.wpa2Personal], band2GHz: true),
            WiFiRadio(bytes: Data("Cafe ".utf8), bssid: id, security: [.wpa2Personal], band2GHz: true)
        ] {
            for mode in [CWSecurity.wpa3Personal, .unknown] {
                let f = try SharingFixture()
                let previous = try data(f.run())
                f.onRead = { _ = try ActiveWiFi(bytes: bytes, security: mode, interface: "simulation", bssid: id, radios: [radio]) }
                let suggestion = try data(f.run())
                try check(suggestion.text("ssid") == "Cafe" && suggestion.text("manual").contains("2,4 GHz") && suggestion.count == 2)
                _ = try data(f.run(previous), "wifi_changed")
                try check(f.keys == 0 && f.confirmations == 0 && f.opens == 0 && f.mock.writes.isEmpty)
            }
        }
    }
    test("Partage Mac : CLI, TCP, paire VID/PID et paramètres libres refusés sans accès") {
        for action in ["computer_wifi_preview", "computer_wifi_apply", "computer_wifi_networks"] {
            let service = Service(devices: { throw Failure("USB interdit") })
            _ = try data(service.run(["action": action]), "invalid")
        }
        let f = try SharingFixture()
        for invalid in [["mode": "net"], ["usb_id": device.pair], ["session": ""], ["session": "stale"],
                        ["ip": "127.0.0.1"], ["password": "injected"]] {
            _ = try data(f.run(overrides: invalid), "changed")
        }
        _ = try data(f.run(f.network.metadata), "wifi_changed")
        let metadata = try data(f.run())
        _ = try data(f.run(metadata, overrides: ["ssid": "Autre"]), "wifi_changed")
        try check(f.reads == 1 && f.keys == 0 && f.confirmations == 0 && f.mock.writes.isEmpty)
    }
    test("Recherche Mac : réseaux compatibles en 2,4 GHz uniquement, sans clé ni identifiant de borne") {
        let f = try SharingFixture()
        let request = ["action": "computer_wifi_networks"]
        func radio(_ name: String, _ mode: CWSecurity, band: Bool = true) -> WiFiRadio {
            WiFiRadio(bytes: Data(name.utf8), bssid: "02:00:00:00:00:01", security: [mode], band2GHz: band)
        }
        f.radios = [radio("  Cafe  ", .wpa3Transition), radio("  Cafe  ", .wpa2Personal),
                    radio("Incompatible", .wpa3Personal), radio("5GHz", .wpa2Personal, band: false),
                    radio("Autre", .wpaEnterprise), radio("Café", .wpa2Personal), radio("", .none),
                    radio("Libre", .none), radio("Local", .wpaPersonal), radio("Personnel", .personal)]
        _ = try data(f.run(overrides: request), "computer_wifi")
        try check(f.scans == 0)
        f.onPermission = { true }
        _ = try data(f.run(overrides: ["action": "computer_wifi_networks", "ssid": "injecté"]), "changed")
        let previous = try data(f.run())
        let result = try data(f.run(overrides: request))
        let rows = result["networks"] as? [Object] ?? []
        try check(rows.map { $0.text("ssid") } == ["  Cafe  ", "Libre", "Local", "Personnel"])
        try check(rows.map { $0.text("security") } == ["WPA2PSK", "OPEN", "WPAPSK", "WPA2PSK"])
        try check(rows.last?["confirmWPA2"] as? Bool == true)
        try check(!String(describing: result).contains("02:00:00:00:00:01"))
        _ = try data(f.run(previous), "wifi_changed")
        try check(f.scans == 1 && f.keys == 0 && f.confirmations == 0 && f.mock.writes.isEmpty)
    }
    test("Partage Mac : session inactive et permission de réseau refusée") {
        let f = try SharingFixture()
        f.active = false
        _ = try data(f.run(), "cancelled")
        try check(f.reads == 0 && f.access == 0)
        f.active = true
        f.bridge = ComputerWiFi(current: { _ in throw ActiveWiFi.Unavailable() },
                                password: { [unowned f] _ in f.keys += 1; return nil })
        _ = try data(f.run(), "computer_wifi")
        try check(f.access == 1 && f.keys == 0 && f.confirmations == 0 && f.mock.writes.isEmpty)
    }
    test("Partage Mac : page invalidée pendant une autorisation accordée ou refusée") {
        for granted in [false, true] {
            let f = try SharingFixture()
            f.onRead = { throw ActiveWiFi.Unavailable() }
            f.onPermission = { [unowned f] in f.active = false; return granted }
            _ = try data(f.run(), "cancelled")
            f.active = true
            _ = try data(f.run(f.network.metadata), "wifi_changed")
            try check(f.access == 1 && f.reads == 1 && f.confirmations == 0 && f.keys == 0)
        }
    }
    test("Partage Mac : délai de 45 secondes avant, pendant et après l’autorisation") {
        for stage in ["first", "permission", "retry"] {
            let f = try SharingFixture()
            f.onRead = { [unowned f] in
                if f.reads == 1 {
                    if stage == "first" { f.seconds = 45 }
                    throw ActiveWiFi.Unavailable()
                }
                if stage == "retry" { f.seconds = 45 }
            }
            f.onPermission = { [unowned f] in
                if stage == "permission" { f.seconds = 45 }
                return true
            }
            _ = try data(f.run(), "cancelled")
            f.seconds = 0
            _ = try data(f.run(f.network.metadata), "wifi_changed")
            try check(f.access == (stage == "first" ? 0 : 1) && f.reads == (stage == "retry" ? 2 : 1))
            try check(f.confirmations == 0 && f.keys == 0)
        }
    }
    test("Partage Mac : diagnostic exact du réseau après autorisation") {
        for unavailable in [false, true] {
            let f = try SharingFixture()
            f.onPermission = { true }
            f.onRead = { [unowned f] in
                if f.reads == 1 || unavailable { throw ActiveWiFi.Unavailable() }
                throw Issue("Sécurité incompatible.", "computer_wifi")
            }
            let error = try data(f.run(), "computer_wifi").text("error")
            try check(unavailable ? error.contains("localisation") : error == "Sécurité incompatible.")
            try check(f.access == 1 && f.reads == 2 && f.keys == 0)
        }
    }
    test("Partage Mac : une nouvelle session USB impose un nouvel aperçu") {
        let f = try SharingFixture()
        let preview = try data(f.run())
        let reconnected = USBDevice(vendor: device.vendor, product: device.product, address: device.address,
                                    model: device.model, serial: device.serial, location: device.location, session: "121")
        f.available = [reconnected]
        let actual: Object = ["session": reconnected.session]
        _ = try data(f.run(preview, overrides: actual), "changed")
        try check(f.confirmations == 0 && f.keys == 0 && f.opens == 0 && f.mock.writes.isEmpty)
        let fresh = try data(f.run(overrides: actual))
        let receipt = try data(f.run(fresh, overrides: actual))
        try check(receipt["pending"] as? Bool == true && f.confirmations == 1 && f.keys == 1 && f.opens == 1)
    }
    test("Partage Mac : aperçu sans clé, DHCP, reçu sans secret et vérification sans réécriture") {
        let f = try SharingFixture()
        let preview = try data(f.run())
        try check(preview as? [String: String] == f.network.metadata && f.keys == 0 && f.access == 0)
        let result = f.run(preview)
        let receipt = try data(result)
        try check(f.confirmations == 1 && f.keys == 1 && f.guardStates == [true, false])
        try check(f.mock.saved["wifi_sta_password"] == f.key && f.mock.saved["wifi_dhcp"] == "enable")
        try check(f.mock.saved["wifi_sta_name"] == "  Boutique  " && receipt["pending"] as? Bool == true)
        let json = try JSONSerialization.data(withJSONObject: result)
        try check(!String(decoding: json, as: UTF8.self).contains("simulation-123"))
        let writes = f.mock.writes.count
        let expected = receipt["expected"] as? [String: String] ?? [:]
        let proof = try data(f.mock.run("verify", params: ["expected": expected]))
        try check(proof["verified"] as? Bool == true)
        try check(!f.mock.writes.dropFirst(writes).contains { $0.hasPrefix("setval") })
        _ = try data(f.run(preview), "wifi_changed")
        try check(f.keys == 1)
    }
    test("Partage Mac : réseau ouvert sans trousseau, refus natif et expiration") {
        let open = try SharingFixture(.none)
        _ = try data(open.run(data(open.run())))
        try check(open.keys == 0 && open.mock.saved["wifi_sta_auth"] == "OPEN" && open.confirmations == 1)
        for scenario in ["deny", "late", "closed", "changed"] {
            let f = try SharingFixture()
            let preview = try data(f.run())
            f.onConfirm = { [unowned f] in
                switch scenario {
                case "deny": f.granted = false
                case "late": f.seconds = 45
                case "closed": f.active = false
                default: f.available = [other]
                }
            }
            _ = try data(f.run(preview), scenario == "changed" ? "changed" : "cancelled")
            try check(f.keys == 0 && f.guardStates.isEmpty && f.mock.writes.isEmpty)
        }
    }
    test("Partage Mac : clé refusée, délai, changement de profil ou USB après consentement") {
        for (scenario, code) in [("refused", "wifi_key"), ("late", "cancelled"), ("usb", "changed"),
                                 ("profile", "wifi_changed"), ("beforeWrite", "wifi_changed")] {
            let f = try SharingFixture()
            let changed = try profile(.wpaPersonalMixed)
            let preview = try data(f.run())
            f.onAccess = { [unowned f] in
                switch scenario {
                case "refused": f.key = nil
                case "late": f.seconds = 60
                case "usb": f.available = []
                case "profile": f.network = changed
                default: break
                }
            }
            f.onRead = { [unowned f] in
                if scenario == "beforeWrite" && !f.mock.writes.isEmpty { f.network = changed }
            }
            _ = try data(f.run(preview), code)
            try check(f.keys == 1 && f.guardStates.isEmpty && !f.mock.writes.contains { $0.hasPrefix("setval") })
        }
    }
    test("Partage Mac : garde libérée même si le module refuse la clé") {
        let f = try SharingFixture()
        f.mock.refuse.insert("set_wifi_sta_password")
        let result = try f.run(data(f.run()))
        _ = try data(result, "refused")
        try check(f.guardStates == [true, false] && !String(describing: result).contains("simulation-123"))
    }
    test("Signal Mac : priorité au 2,4 GHz, alerte 5 GHz seul, hors portée, aucune fuite BSSID") {
        let ssid = "  Boutique  "
        let bytes = Data(ssid.utf8)
        let r2 = WiFiRadio(bytes: bytes, bssid: "02:00:00:00:00:11", security: [.wpa2Personal],
                           band2GHz: true, rssi: -64, noise: -94, channel: 6, band: "2.4")
        let r2Weak = WiFiRadio(bytes: bytes, bssid: "02:00:00:00:00:12", security: [.wpa2Personal],
                               band2GHz: true, rssi: -78, noise: -95, channel: 11, band: "2.4")
        let r5 = WiFiRadio(bytes: bytes, bssid: "02:00:00:00:00:13", security: [.wpa2Personal],
                           band2GHz: false, rssi: -48, noise: -92, channel: 36, band: "5")
        let mixed = WiFiRadio.signalSummary(for: ssid, radios: [r2Weak, r5, r2], connected: true)
        try check(mixed["found"] as? Bool == true && mixed["found_2ghz"] as? Bool == true)
        try check(mixed["rssi"] as? Int == -64 && mixed["snr"] as? Int == 30 && mixed["channel"] as? Int == 6)
        try check(mixed["rating"] as? String == "good" && mixed["quality"] as? Int == 72)
        try check(mixed["ap_count"] as? Int == 3 && mixed["ap_count_2ghz"] as? Int == 2)
        try check(mixed["best_other_band"] as? String == "5" && mixed["best_other_rssi"] as? Int == -48)
        try check(!String(describing: mixed).contains("02:00:00:00:00"))

        let only5 = WiFiRadio.signalSummary(for: ssid, radios: [r5])
        try check(only5["found"] as? Bool == true && only5["found_2ghz"] as? Bool == false && only5.text("band") == "5")

        let absent = WiFiRadio.signalSummary(for: ssid, radios: [])
        try check(absent["found"] as? Bool == false && absent["rating"] as? String == "absent" && absent["quality"] as? Int == 0)

        let liveOnly = WiFiRadio.signalSummary(for: ssid, radios: [], connected: true, liveRSSI: -52, liveNoise: -90, liveChannel: 1, liveBand: "2.4")
        try check(liveOnly["found"] as? Bool == true && liveOnly["rating"] as? String == "excellent" && liveOnly["rssi"] as? Int == -52)

        var active = true, permitted = false, calls = 0
        let cw = ComputerWiFi(signal: { requested in
            calls += 1
            return WiFiRadio.signalSummary(for: requested, radios: [r2])
        })
        let win = ComputerWiFi.Window(generation: 1, elapsed: { .seconds(0) }, valid: { active },
                                      requestAccess: { permitted }, confirm: { _, _ in false }, writing: { _ in false })
        _ = try data(cw.measureSignal(["action": "computer_wifi_signal", "ssid": ""], window: win), "invalid")
        _ = try data(cw.measureSignal(["action": "computer_wifi_signal", "ssid": "ok", "extra": "x"], window: win), "invalid")
        _ = try data(cw.measureSignal(["action": "computer_wifi_signal", "ssid": ssid], window: win), "computer_wifi")
        try check(calls == 0)
        permitted = true
        let ok = try data(cw.measureSignal(["action": "computer_wifi_signal", "ssid": ssid], window: win))
        try check(calls == 1 && ok["found_2ghz"] as? Bool == true)
        active = false
        _ = try data(cw.measureSignal(["action": "computer_wifi_signal", "ssid": ssid], window: win), "cancelled")
        try check(calls == 1)
    }
}
