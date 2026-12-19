import Foundation
import CoreWLAN

/// Only used locally. A second access point with the same name is not proof
/// that the current connection supports WPA2.
struct WiFiRadio {
    let bytes: Data
    let bssid: String?
    let security: Set<CWSecurity>
    let band2GHz: Bool
    let rssi: Int?
    let noise: Int?
    let channel: Int?
    let band: String

    init(bytes: Data, bssid: String?, security: Set<CWSecurity>, band2GHz: Bool,
         rssi: Int? = nil, noise: Int? = nil, channel: Int? = nil, band: String = "") {
        self.bytes = bytes
        self.bssid = bssid?.lowercased()
        self.security = security
        self.band2GHz = band2GHz
        self.rssi = rssi
        self.noise = noise
        self.channel = channel
        self.band = band.isEmpty ? (band2GHz ? "2.4" : "") : band
    }

    init?(_ network: CWNetwork) {
        guard let bytes = network.ssidData else { return nil }
        let modes: [CWSecurity] = [.none, .WEP, .dynamicWEP, .wpaPersonal, .wpaPersonalMixed, .wpa2Personal,
            .personal, .wpa3Personal, .wpa3Transition, .enterprise, .wpaEnterprise, .wpaEnterpriseMixed,
            .wpa2Enterprise, .wpa3Enterprise, .OWE, .oweTransition]
        let channelBand = network.wlanChannel?.channelBand
        let bandName: String
        switch channelBand {
        case .band2GHz: bandName = "2.4"
        case .band5GHz: bandName = "5"
        case .band6GHz: bandName = "6"
        default: bandName = ""
        }
        self.init(bytes: bytes, bssid: network.bssid, security: Set(modes.filter(network.supportsSecurity)),
                  band2GHz: channelBand == .band2GHz,
                  rssi: network.rssiValue != 0 ? network.rssiValue : nil,
                  noise: network.noiseMeasurement != 0 ? network.noiseMeasurement : nil,
                  channel: network.wlanChannel?.channelNumber,
                  band: bandName)
    }

    var personalMode: CWSecurity? {
        guard security.isDisjoint(with: [.none, .WEP, .dynamicWEP, .enterprise, .wpaEnterprise, .wpaEnterpriseMixed,
                                         .wpa2Enterprise, .wpa3Enterprise, .OWE, .oweTransition]) else { return nil }
        if !security.isDisjoint(with: [.wpa2Personal, .wpaPersonalMixed, .wpa3Transition]) { return .wpa2Personal }
        if security.contains(.wpaPersonal) && !security.contains(.wpa3Personal) { return .wpaPersonal }
        return nil
    }

    static func nearby() throws -> [WiFiRadio] {
        guard let wifi = CWWiFiClient.shared().interface(), wifi.powerOn() else {
            throw Issue("Activez le Wi-Fi du Mac pour rechercher les réseaux à proximité.", "computer_wifi")
        }
        do {
            return try wifi.scanForNetworks(withSSID: nil).compactMap(WiFiRadio.init)
        } catch {
            throw Issue("Le Mac n’a pas pu rechercher les réseaux Wi-Fi à proximité.", "computer_wifi")
        }
    }

    static func suggestions(_ radios: [WiFiRadio]) -> [Object] {
        var seen = Set<String>()
        var networks = [Object]()
        for radio in radios where radio.band2GHz {
            guard let name = String(data: radio.bytes, encoding: .ascii),
                  !name.trimmingCharacters(in: .whitespaces).isEmpty,
                  (try? Printer.validateText(name, label: "SSID", limit: 32)) != nil else { continue }
            let auth: String, cipher: String
            let generic = radio.security == [.personal]
            if radio.personalMode == .wpa2Personal || generic { (auth, cipher) = ("WPA2PSK", "AES") }
            else if radio.personalMode == .wpaPersonal { (auth, cipher) = ("WPAPSK", "TKIP") }
            else if radio.security == [.none] { (auth, cipher) = ("OPEN", "NONE") }
            else { continue }
            guard seen.insert(name + "\0" + auth).inserted else { continue }
            var row: Object = ["ssid": name, "security": auth, "extra": cipher]
            if generic { row["confirmWPA2"] = true }
            networks.append(row)
        }
        return networks.sorted { $0.text("ssid") < $1.text("ssid") }
    }

    static func quality(fromRSSI rssi: Int) -> Int {
        min(100, max(0, 2 * (rssi + 100)))
    }

    static func rating(found: Bool, rssi: Int?, quality: Int) -> String {
        guard found else { return "absent" }
        if let rssi {
            if rssi >= -55 { return "excellent" }
            if rssi >= -67 { return "good" }
            if rssi >= -75 { return "fair" }
            if rssi >= -85 { return "weak" }
            return "very_weak"
        }
        if quality >= 90 { return "excellent" }
        if quality >= 66 { return "good" }
        if quality >= 50 { return "fair" }
        if quality >= 30 { return "weak" }
        return "very_weak"
    }

    /// Never expose BSSIDs or credentials. Prefer the strongest 2.4 GHz AP since
    /// TP85 / TP90 printers only support 2.4 GHz.
    static func signalSummary(for ssid: String, radios: [WiFiRadio], connected: Bool = false,
                              liveRSSI: Int? = nil, liveNoise: Int? = nil,
                              liveChannel: Int? = nil, liveBand: String = "") -> Object {
        let target = Data(ssid.utf8)
        let matching = radios.filter { $0.bytes == target }
        let on2GHz = matching.filter { $0.band2GHz }
        let others = matching.filter { !$0.band2GHz }
        func strongest(_ list: [WiFiRadio]) -> WiFiRadio? {
            list.max { ($0.rssi ?? Int.min) < ($1.rssi ?? Int.min) }
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        var result: Object = [
            "ssid": ssid,
            "connected": connected,
            "ap_count": matching.count,
            "ap_count_2ghz": on2GHz.count,
            "measured_at": formatter.string(from: Date())
        ]
        if let best = strongest(on2GHz) ?? strongest(others) {
            let found2GHz = !on2GHz.isEmpty
            let rssi = best.rssi ?? (connected && best.band == liveBand ? liveRSSI : nil)
            let noise = best.noise ?? (connected && best.band == liveBand ? liveNoise : nil)
            let quality = rssi.map(Self.quality(fromRSSI:)) ?? 0
            result["found"] = true
            result["found_2ghz"] = found2GHz
            result["quality"] = quality
            result["rating"] = Self.rating(found: true, rssi: rssi, quality: quality)
            result["band"] = best.band
            if let rssi { result["rssi"] = rssi }
            if let noise {
                result["noise"] = noise
                if let rssi { result["snr"] = rssi - noise }
            }
            if let channel = best.channel { result["channel"] = channel }
            if found2GHz, let other = strongest(others), !other.band.isEmpty {
                result["best_other_band"] = other.band
                if let otherRSSI = other.rssi {
                    result["best_other_rssi"] = otherRSSI
                    result["best_other_quality"] = Self.quality(fromRSSI: otherRSSI)
                }
            }
            return result
        }
        if connected, let liveRSSI {
            let quality = Self.quality(fromRSSI: liveRSSI)
            result["found"] = true
            result["found_2ghz"] = liveBand == "2.4"
            result["quality"] = quality
            result["rating"] = Self.rating(found: true, rssi: liveRSSI, quality: quality)
            result["band"] = liveBand
            result["rssi"] = liveRSSI
            result["ap_count"] = 1
            result["ap_count_2ghz"] = liveBand == "2.4" ? 1 : 0
            if let liveNoise {
                result["noise"] = liveNoise
                result["snr"] = liveRSSI - liveNoise
            }
            if let liveChannel { result["channel"] = liveChannel }
            return result
        }
        result["found"] = false
        result["found_2ghz"] = false
        result["quality"] = 0
        result["rating"] = "absent"
        result["band"] = ""
        return result
    }

    static func measureSignal(for ssid: String) throws -> Object {
        guard let wifi = CWWiFiClient.shared().interface(), wifi.powerOn() else {
            throw Issue("Activez le Wi-Fi du Mac pour mesurer le signal à proximité.", "computer_wifi")
        }
        let target = Data(ssid.utf8)
        let connected = wifi.ssidData() == target
        let liveRSSI = connected && wifi.rssiValue() != 0 ? wifi.rssiValue() : nil
        let liveNoise = connected && wifi.noiseMeasurement() != 0 ? wifi.noiseMeasurement() : nil
        let liveChannel = connected ? wifi.wlanChannel()?.channelNumber : nil
        let liveBand: String
        switch connected ? wifi.wlanChannel()?.channelBand : nil {
        case .band2GHz: liveBand = "2.4"
        case .band5GHz: liveBand = "5"
        case .band6GHz: liveBand = "6"
        default: liveBand = ""
        }
        let radios: [WiFiRadio]
        do {
            radios = try wifi.scanForNetworks(withSSID: target).compactMap(WiFiRadio.init)
        } catch {
            let cached = (wifi.cachedScanResults() ?? []).compactMap(WiFiRadio.init).filter { $0.bytes == target }
            if !cached.isEmpty || connected {
                radios = cached
            } else {
                throw Issue("Le Mac n’a pas pu mesurer le signal Wi-Fi à proximité.", "computer_wifi")
            }
        }
        return signalSummary(for: ssid, radios: radios, connected: connected,
                             liveRSSI: liveRSSI, liveNoise: liveNoise,
                             liveChannel: liveChannel, liveBand: liveBand)
    }
}

struct ActiveWiFi: Equatable {
    let ssid: String
    let security: CWSecurity
    let interface: String
    private let bssid: String?
    let confirmWPA2: Bool
    let auth: String
    let encry: String
    var metadata: [String: String] { ["ssid": ssid, "auth": auth, "encry": encry] }

    /// A suggestion is never saved as an authorized preview. The regular form
    /// requires the user to enter a key and explicitly confirm the settings.
    struct Manual: Error {
        let ssid: String
        let reason: String
    }

    init(bytes: Data, security: CWSecurity, interface: String, bssid: String? = nil,
         radios: [WiFiRadio] = []) throws {
        guard let name = String(data: bytes, encoding: .ascii),
              !name.trimmingCharacters(in: .whitespaces).isEmpty,
              (try? Printer.validateText(name, label: "SSID", limit: 32)) != nil else {
            throw Issue("Nom Wi-Fi incompatible avec l’imprimante. Utilisez 1 à 32 caractères ASCII sans guillemet double.", "computer_wifi")
        }
        self.ssid = name
        self.security = security
        self.interface = interface
        self.bssid = bssid?.lowercased()
        let radio = bssid.flatMap { id in
            validMAC(id) ? radios.first { $0.bytes == bytes && $0.bssid == id.lowercased() } : nil
        }
        let advertised = radio?.personalMode
        let generic = security == .personal && (radio?.security.isSubset(of: [.personal]) ?? true)
        confirmWPA2 = generic
        let mode: CWSecurity
        switch security {
        case .personal where generic:
            // macOS only identified a personal network. Require the user to
            // confirm WPA2 availability in the native dialog before sharing.
            mode = .wpa2Personal
        case .personal, .unknown, .wpa3Personal:
            guard let advertised, security != .wpa3Personal || advertised == .wpa2Personal else {
                let wpa3 = security == .wpa3Personal || radio?.security.contains(.wpa3Personal) == true
                let reason = wpa3 ? "Le Mac indique WPA3. L’imprimante ne prend pas en charge le WPA3 seul."
                                  : "Le Mac ne précise pas la sécurité de ce réseau."
                throw Manual(ssid: name, reason: reason + " Si le réseau accepte aussi le WPA2 personnel en 2,4 GHz, saisissez son mot de passe. Sinon, choisissez un autre réseau.")
            }
            mode = advertised
        default: mode = security
        }
        switch mode {
        case .none: (auth, encry) = ("OPEN", "NONE")
        case .wpaPersonal: (auth, encry) = ("WPAPSK", "TKIP")
        case .wpa2Personal, .wpaPersonalMixed, .wpa3Transition: (auth, encry) = ("WPA2PSK", "AES")
        case .enterprise, .wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .wpa3Enterprise, .dynamicWEP:
            throw Issue("Ce réseau d’entreprise ne peut pas être partagé avec l’imprimante. Choisissez un Wi-Fi personnel en 2,4 GHz.", "computer_wifi")
        default: throw Issue("Le partage ne prend pas en charge cette sécurité. Choisissez un réseau personnel WPA ou WPA2 en 2,4 GHz.", "computer_wifi")
        }
    }

    struct Unavailable: Error {}

    func sameAssociation(_ bytes: Data, interface: String, security: CWSecurity, bssid: String?) -> Bool {
        self.interface == interface && self.security == security && self.bssid == bssid?.lowercased() &&
            Data(ssid.utf8) == bytes
    }

    static func current(_ previous: ActiveWiFi?) throws -> ActiveWiFi {
        guard let wifi = CWWiFiClient.shared().interface(), let name = wifi.interfaceName,
              wifi.powerOn(), wifi.interfaceMode() == .station else {
            throw Issue("Connectez ce Mac à un réseau Wi-Fi personnel.", "computer_wifi")
        }
        guard let bytes = wifi.ssidData() else { throw Unavailable() }
        let security = wifi.security()
        guard [.personal, .wpa3Personal, .unknown].contains(security) else {
            return try ActiveWiFi(bytes: bytes, security: security, interface: name)
        }
        let bssid = wifi.bssid()?.lowercased()
        // Recheck the live association every time, without starting another
        // blocking radio scan during confirmation, keychain access or writes.
        if let previous {
            guard previous.sameAssociation(bytes, interface: name, security: security, bssid: bssid) else { throw Unavailable() }
            return previous
        }
        var radios = [WiFiRadio]()
        if let bssid, validMAC(bssid) {
            func matching(_ results: Set<CWNetwork>?) -> [WiFiRadio] {
                (results ?? []).filter { $0.ssidData == bytes && $0.bssid?.lowercased() == bssid }.compactMap(WiFiRadio.init)
            }
            radios = matching(wifi.cachedScanResults())
            if radios.first?.personalMode == nil {
                let fresh = matching(try? wifi.scanForNetworks(withSSID: bytes))
                if !fresh.isEmpty { radios = fresh }
            }
            guard wifi.ssidData() == bytes, wifi.bssid()?.lowercased() == bssid, wifi.security() == security else {
                throw Issue("La connexion Wi-Fi du Mac a changé. Relancez le partage.", "wifi_changed")
            }
        }
        return try ActiveWiFi(bytes: bytes, security: security, interface: name, bssid: bssid, radios: radios)
    }
}

/// Confined to the printer queue. The page can echo the preview, but never
/// chooses a keychain item or receives the password.
final class ComputerWiFi {
    struct Window {
        let generation: Int
        let elapsed: () -> Duration
        let valid: () -> Bool
        let requestAccess: () -> Bool
        let confirm: (ActiveWiFi, USBDevice) -> Bool
        let writing: (Bool) -> Bool
    }

    private var preview: (network: ActiveWiFi, id: String, session: String, generation: Int)?
    private let current: (ActiveWiFi?) throws -> ActiveWiFi
    private let nearby: () throws -> [WiFiRadio]
    private let signal: (String) throws -> Object
    private let password: ((ActiveWiFi) -> String?)?

    init(current: @escaping (ActiveWiFi?) throws -> ActiveWiFi = ActiveWiFi.current,
         nearby: @escaping () throws -> [WiFiRadio] = WiFiRadio.nearby,
         signal: @escaping (String) throws -> Object = WiFiRadio.measureSignal,
         password: ((ActiveWiFi) -> String?)? = nil) {
        self.current = current
        self.nearby = nearby
        self.signal = signal
        self.password = password
    }

    // Only the confirmed, still active personal network may be queried.
    // Never retry a denial, cancellation or authentication failure.
    static func savedPassword(for network: ActiveWiFi, recheck: () throws -> Void,
                              lookup: (CWKeychainDomain, Data) -> (OSStatus, String?) = { domain, ssid in
        var value: NSString?
        let status = CWKeychainFindWiFiPassword(domain, ssid, &value)
        return (status, value as String?)
    }) throws -> String {
        let missing = Issue("La clé de ce réseau est absente des trousseaux accessibles au Mac. Le réseau est prérempli. Saisissez son mot de passe.", "wifi_key")
        guard network.auth == "WPAPSK" || network.auth == "WPA2PSK" else { throw missing }
        let ssid = Data(network.ssid.utf8)
        for domain in [CWKeychainDomain.user, .system] {
            if domain == .system { try recheck() }
            let (status, value) = lookup(domain, ssid)
            if status == errSecSuccess, let value, !value.isEmpty { return value }
            if status == errSecItemNotFound || status == errSecSuccess { continue }
            if status == errSecUserCanceled {
                throw Issue("Accès au trousseau annulé. Aucun réglage Wi-Fi envoyé.", "cancelled")
            }
            throw Issue("Le Mac n’a pas autorisé la lecture de la clé Wi-Fi. Le réseau est prérempli. Saisissez son mot de passe.", "wifi_key")
        }
        throw missing
    }

    func measureSignal(_ body: Object, window: Window) -> Object {
        do {
            let allowed = Set(["action", "ssid", "verbose"])
            guard body["action"] as? String == "computer_wifi_signal",
                  Set(body.keys).isSubset(of: allowed),
                  let ssid = body["ssid"] as? String,
                  !ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Issue("Indiquez le nom du réseau Wi-Fi à mesurer.", "invalid")
            }
            try Printer.validateText(ssid, label: "Le nom du réseau", limit: 32)
            let cancelled = Issue("Mesure annulée ou expirée.", "cancelled")
            func checkValid() throws {
                guard window.valid(), window.elapsed() < .seconds(45) else { throw cancelled }
            }
            try checkValid()
            let authorized = window.requestAccess()
            try checkValid()
            guard authorized else {
                throw Issue("Pour mesurer le signal Wi-Fi, autorisez la localisation de TP85 Tool dans Réglages Système.", "computer_wifi")
            }
            let result = try signal(ssid)
            try checkValid()
            return ["ok": true, "data": result]
        } catch {
            let issue = error as? Issue ?? Issue("Impossible de mesurer le signal Wi-Fi.", "computer_wifi")
            return ["ok": false, "data": ["code": issue.code, "error": issue.message]]
        }
    }

    func run(_ body: Object, service: Service, window: Window) -> Object {
        do {
            let data = try execute(body, service: service, window: window)
            return ["ok": true, "data": data]
        } catch let manual as ActiveWiFi.Manual {
            return ["ok": true, "data": ["ssid": manual.ssid, "manual": manual.reason]]
        } catch {
            let issue = error as? Issue ?? Issue("Partage impossible. Vérifiez l’imprimante et le réseau Wi-Fi.", "computer_wifi")
            return ["ok": false, "data": ["code": issue.code, "error": issue.message]]
        }
    }

    private func execute(_ body: Object, service: Service, window: Window) throws -> Object {
        let previous = preview
        preview = nil
        let cancelled = Issue("Partage annulé ou expiré. Aucun réglage envoyé.", "cancelled")
        let changed = Issue("La connexion Wi-Fi du Mac a changé. Relancez l’aperçu.", "wifi_changed")
        let keyFailure = Issue("La clé enregistrée est incompatible avec l’imprimante. Utilisez 8 à 63 caractères ASCII sans guillemet double ou 64 chiffres hexadécimaux.", "wifi_key")
        let isPreview = body.text("action") == "computer_wifi_preview"
        let isList = body.text("action") == "computer_wifi_networks"
        let isApply = body.text("action") == "computer_wifi_apply"
        var allowed = Set(["action", "mode", "usb_id", "session", "verbose"])
        if isApply { allowed.formUnion(["ssid", "auth", "encry"]) }
        guard isPreview || isList || isApply,
              Set(body.keys).isSubset(of: allowed), body["mode"] as? String == "usb",
              let id = body["usb_id"] as? String, let session = body["session"] as? String else {
            throw Issue("Sélectionnez une imprimante USB.", "changed")
        }
        let device = try service.confirmedUSB(id: id, session: session)
        func requireValidPreview() throws {
            guard window.valid(), window.elapsed() < .seconds(45) else { throw cancelled }
        }
        try requireValidPreview()
        if isList {
            let authorized = window.requestAccess()
            try requireValidPreview()
            guard authorized else {
                throw Issue("Pour afficher les réseaux du Mac, autorisez la localisation de TP85 Tool dans Réglages Système.", "computer_wifi")
            }
            let radios = try nearby()
            try requireValidPreview()
            _ = try service.confirmedUSB(id: id, session: session)
            return ["networks": WiFiRadio.suggestions(radios)]
        }
        if isPreview {
            func readNetwork() throws -> ActiveWiFi {
                // Invalidation takes priority even when the system lookup failed.
                let result = Result { try current(nil) }
                try requireValidPreview()
                return try result.get()
            }
            let network: ActiveWiFi
            do { network = try readNetwork() }
            catch is ActiveWiFi.Unavailable {
                let unavailable = Issue("Wi-Fi indisponible. Vérifiez la connexion et l’autorisation de localisation de TP85 Tool dans Réglages Système.", "computer_wifi")
                let authorized = window.requestAccess()
                try requireValidPreview()
                guard authorized else { throw unavailable }
                do { network = try readNetwork() }
                catch is ActiveWiFi.Unavailable { throw unavailable }
            }
            preview = (network, device.id, device.session, window.generation)
            var result: Object = network.metadata
            if network.confirmWPA2 { result["confirmWPA2"] = true }
            return result
        }
        guard let previous, previous.generation == window.generation else { throw changed }
        guard previous.id == device.id, previous.session == device.session else {
            throw Issue("La connexion USB a changé. Relancez l’aperçu.", "changed")
        }
        guard previous.network.metadata.allSatisfy({ body[$0.key] as? String == $0.value }) else { throw changed }
        let network = previous.network
        func recheck() throws {
            guard window.valid() else { throw cancelled }
            _ = try service.confirmedUSB(id: id, session: session)
            guard (try? current(network)) == network else { throw changed }
            guard window.valid(), window.elapsed() < .seconds(60) else { throw cancelled }
        }
        try recheck()
        guard window.elapsed() < .seconds(45), window.confirm(network, device),
              window.elapsed() < .seconds(45) else { throw cancelled }
        try recheck()
        return try autoreleasepool {
            var fields: Object = network.metadata
            if network.auth != "OPEN" {
                let secret: String?
                if let password { secret = password(network) }
                else { secret = try Self.savedPassword(for: network, recheck: recheck) }
                try recheck()
                guard let secret else { throw Issue("Clé indisponible. Saisissez le mot de passe du réseau.", "wifi_key") }
                fields["password"] = secret
            }
            guard let plan = try? WiFiPlan(fields, ap: false) else { throw keyFailure }
            fields.removeValue(forKey: "password")
            var started = false
            defer { if started { _ = window.writing(false) } }
            return try service.applyComputerWiFi(plan, to: device) {
                try recheck()
                guard window.writing(true) else { throw cancelled }
                started = true
            }
        }
    }
}

/// Only the main thread can admit a request or begin writing.
struct SharingHost {
    private enum Phase { case idle, preparing, writing }
    private var phase = Phase.idle
    var writing: Bool { phase == .writing }

    mutating func admit(otherWrite: Bool) -> Bool {
        guard !otherWrite, phase == .idle else { return false }
        phase = .preparing
        return true
    }

    mutating func beginWrite(otherWrite: Bool) -> Bool {
        guard !otherWrite, phase == .preparing else { return false }
        phase = .writing
        return true
    }

    mutating func endWrite() {
        if writing { phase = .preparing }
    }

    mutating func finish() { phase = .idle }
}

/// Elapsed time includes queueing and system dialogs. Only the worker waits.
struct SharingDeadline {
    let elapsed: () -> Duration
    var sleep: (Int) -> Void = { Thread.sleep(forTimeInterval: Double($0) / 1000) }

    // Check on the main thread immediately before presenting the system prompt.
    func startPermission(_ request: () -> Void) -> Bool {
        guard elapsed() < .seconds(45) else { return false }
        request()
        return true
    }

    func confirm(pageValid: @escaping () -> Bool, show: (@escaping () -> Bool) -> Bool) -> Bool {
        let valid = { pageValid() && elapsed() < .seconds(45) }
        return valid() && show(valid) && valid()
    }

    // nil means the system is still responding. Invalidation is a final false.
    private func wait(milliseconds: Int, step: Int, limit: Duration, check: () -> Bool?) -> Bool {
        let end = min(elapsed() + .milliseconds(milliseconds), limit)
        while elapsed() < end {
            if let result = check() { return result && elapsed() < end }
            let remaining = Int((end - elapsed()) / Duration.milliseconds(1))
            // Reserve the last millisecond for a final sample, without waiting
            // until an already-expired global deadline or spinning at the edge.
            guard remaining > 1 else { return false }
            sleep(min(step, remaining - 1))
        }
        return false
    }

    func foreground(check: () -> Bool?) -> Bool {
        wait(milliseconds: 400, step: 25, limit: .seconds(60), check: check)
    }

    func permission(check: () -> Bool?) -> Bool {
        wait(milliseconds: 30000, step: 100, limit: .seconds(45), check: check)
    }
}
