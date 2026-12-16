import Foundation
import CoreWLAN

struct ActiveWiFi: Equatable {
    let ssid: String
    let security: CWSecurity
    let interface: String
    let auth: String
    let encry: String
    var metadata: [String: String] { ["ssid": ssid, "auth": auth, "encry": encry] }

    init(bytes: Data, security: CWSecurity, interface: String) throws {
        guard let name = String(data: bytes, encoding: .ascii),
              !name.trimmingCharacters(in: .whitespaces).isEmpty,
              (try? Printer.validateText(name, label: "SSID", limit: 32)) != nil else {
            throw Issue("Nom Wi-Fi incompatible avec l’imprimante. Utilisez 1 à 32 caractères ASCII sans guillemet double.", "computer_wifi")
        }
        self.ssid = name
        self.security = security
        self.interface = interface
        switch security {
        case .none: (auth, encry) = ("OPEN", "NONE")
        case .wpaPersonal: (auth, encry) = ("WPAPSK", "TKIP")
        case .wpa2Personal, .wpaPersonalMixed, .wpa3Transition: (auth, encry) = ("WPA2PSK", "AES")
        default: throw Issue("Sécurité incompatible. Choisissez un réseau personnel WPA, WPA2 ou ouvert.", "computer_wifi")
        }
    }

    struct Unavailable: Error {}

    static func current() throws -> ActiveWiFi {
        guard let wifi = CWWiFiClient.shared().interface(), let name = wifi.interfaceName,
              wifi.powerOn(), wifi.interfaceMode() == .station else {
            throw Issue("Connectez ce Mac à un réseau Wi-Fi personnel.", "computer_wifi")
        }
        guard let bytes = wifi.ssidData() else { throw Unavailable() }
        return try ActiveWiFi(bytes: bytes, security: wifi.security(), interface: name)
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
    private let current: () throws -> ActiveWiFi
    private let password: (ActiveWiFi) -> String?

    init(current: @escaping () throws -> ActiveWiFi = ActiveWiFi.current,
         password: @escaping (ActiveWiFi) -> String? = { network in
             var value: NSString?
             guard CWKeychainFindWiFiPassword(.user, Data(network.ssid.utf8), &value) == errSecSuccess else { return nil }
             return value as String?
         }) {
        self.current = current
        self.password = password
    }

    func run(_ body: Object, service: Service, window: Window) -> Object {
        do {
            let data = try execute(body, service: service, window: window)
            return ["ok": true, "data": data]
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
        let keyFailure = Issue("Mot de passe indisponible ou incompatible. Saisissez-le manuellement.", "wifi_key")
        let isPreview = body.text("action") == "computer_wifi_preview"
        var allowed = Set(["action", "mode", "usb_id", "session", "verbose"])
        if !isPreview { allowed.formUnion(["ssid", "auth", "encry"]) }
        guard isPreview || body.text("action") == "computer_wifi_apply",
              Set(body.keys).isSubset(of: allowed), body["mode"] as? String == "usb",
              let id = body["usb_id"] as? String, let session = body["session"] as? String else {
            throw Issue("Sélectionnez une imprimante USB.", "changed")
        }
        let device = try service.confirmedUSB(id: id, session: session)
        func requireValidPreview() throws {
            guard window.valid(), window.elapsed() < .seconds(45) else { throw cancelled }
        }
        try requireValidPreview()
        if isPreview {
            func readNetwork() throws -> ActiveWiFi {
                // Invalidation takes priority even when the system lookup failed.
                let result = Result { try current() }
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
            return network.metadata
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
            guard (try? current()) == network else { throw changed }
            guard window.valid(), window.elapsed() < .seconds(60) else { throw cancelled }
        }
        try recheck()
        guard window.elapsed() < .seconds(45), window.confirm(network, device),
              window.elapsed() < .seconds(45) else { throw cancelled }
        try recheck()
        return try autoreleasepool {
            var fields: Object = network.metadata
            if network.auth != "OPEN" {
                let secret = password(network)
                try recheck()
                guard let secret else { throw keyFailure }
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
