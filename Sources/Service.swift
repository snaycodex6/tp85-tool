import Foundation

/// Shared by the macOS window and the JSON command-line entry point. The UI
/// dispatches all calls on a single queue, off the main thread.
final class Service {
    typealias Open = (Object, USBDevice?) throws -> Transport
    private let devices: () throws -> [USBDevice]
    private let open: Open
    private let clock: Timing

    init(clock: Timing = Timing(), devices: @escaping () throws -> [USBDevice] = USBDevice.devices,
         open: @escaping Open = Service.openTransport) {
        self.clock = clock
        self.devices = devices
        self.open = open
    }

    private static func openTransport(_ request: Object, _ usb: USBDevice?) throws -> Transport {
        if let usb { return try USBTransport(usb) }
        guard let port = Int(request.text("port", "9100")) else { throw Issue("Port réseau invalide.") }
        return try TCPTransport(ip: request.text("ip"), port: port)
    }

    func run(_ request: Object) -> Object {
        var lines = [String]()
        let verbose = request["verbose"] as? Bool == true
        do {
            let data = try execute(request) { line in
                if verbose { lines.append(line) }
            }
            return ["ok": true, "data": data, "log": lines.joined(separator: "\n")]
        } catch {
            let issue = error as? Issue ?? Issue("L’opération a échoué. Vérifiez la connexion.", "error")
            lines.append(issue.message)
            return ["ok": false, "log": lines.joined(separator: "\n"), "data": ["error": issue.message, "code": issue.code]]
        }
    }

    private func execute(_ request: Object, log: @escaping (String) -> Void) throws -> Object {
        let action = request.text("action")
        switch action {
        case "validate_wifi", "validate_ap":
            _ = try WiFiPlan(request, ap: action == "validate_ap")
            return ["valid": true]
        case "detect_usb":
            let list = try devices()
            var result: Object = ["devices": list.map(\.json)]
            if list.count == 1 { result["printer"] = list[0].json }
            return result
        case "discover":
            let results = try Discovery().search()
            return ["devices": results, "found": results.map { $0.text("ip") }]
        case "status", "info", "verify", "scan", "test", "config_page", "identify": break
        case "wifi", "ap", "switch", "wifi_default", "raw_set", "raw_do":
            guard request["confirmed"] as? Bool == true else { throw Issue("Confirmez cette opération sur l’imprimante.", "confirmation") }
        case "raw_get": break
        default: throw Issue("Action inconnue.")
        }
        let plan = ["wifi", "ap"].contains(action) ? try WiFiPlan(request, ap: action == "ap") : nil
        let name = request.text("name")
        if action.hasPrefix("raw_") {
            try Printer.validateName(name)
            if action == "raw_get" && ["password", "passphrase", "pwd", "key", "secret", "psk"].contains(where: { name.lowercased().contains($0) }) {
                throw Issue("La lecture des mots de passe et des clés n’est pas disponible.")
            }
            if action == "raw_set" { try Printer.validateText(request.text("value"), label: "La valeur") }
        }
        let usb: USBDevice?
        switch request.text("mode") {
        case "usb":
            usb = try USBDevice.select(devices(), id: request.text("usb_id"), session: request.text("session"))
        case "net":
            guard action != "switch" else { throw Issue("Le changement d’interface nécessite une liaison USB.") }
            usb = nil
        default: throw Issue("Choisissez une imprimante USB ou une adresse IP.")
        }
        let transport = try open(request, usb)
        let p = Printer(transport, clock: clock, log: log)
        try p.drain()
        // Fail closed on a different printer at the same network address.
        if usb == nil && !request.text("serial").isEmpty {
            let serial = try p.get("serial_no").trimmingCharacters(in: .whitespacesAndNewlines)
            guard serial == request.text("serial") else {
                throw Issue("Le numéro de série à cette adresse ne correspond pas à l’imprimante choisie.", "changed")
            }
        }
        switch action {
        case "identify":
            guard usb == nil, !request.text("serial").isEmpty else { throw Issue("Numéro de série manquant.") }
            return ["matched": true]
        case "status", "info", "verify":
            var info = try p.snapshot(usb: usb, extended: action == "info")
            if action == "verify" {
                let proof = try Printer.verify(info, expected: request["expected"] as? [String: String] ?? [:])
                info.merge(proof) { _, value in value }
            }
            return info
        case "scan": return ["networks": try p.scan()]
        case "switch": return try p.switchInterface(to: request.text("target"))
        case "wifi", "ap":
            guard let plan else { throw Issue("Réglages manquants.") }
            return try p.apply(plan)
        case "test":
            let date = DateFormatter()
            date.dateFormat = "dd/MM/yyyy HH:mm:ss"
            let text = "TP85 Tool - Test depuis le Mac\n\(date.string(from: Date()))\n\n\n\n\n"
            try transport.write([0x1b, 64, 0x1b, 97, 1] + text.utf8 + [0x1d, 86, 66, 0])
            return ["message": "Ticket de test envoyé."]
        case "config_page":
            // Spelling used by the firmware.
            try p.send("do", "configguration_page")
            return ["message": "Page de configuration demandée."]
        case "wifi_default":
            try p.send("do", "wifi_default")
            return ["message": "Demande de réinitialisation Wi-Fi envoyée."]
        case "raw_get":
            return ["result": try p.get(name)]
        case "raw_set":
            try p.send("setval", name, request.text("value"))
            guard Printer.isOK(try p.response()) else { throw Issue("Écriture non confirmée.", "unconfirmed") }
            return ["result": "OK"]
        case "raw_do":
            let reply = try p.action(name, timeout: 3)
            return ["result": reply.isEmpty ? "Commande envoyée, sans réponse." : reply]
        default: throw Issue("Action inconnue.")
        }
    }
}

func commandMode() {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    var result: Object
    if input.count <= 32768, let body = try? JSONSerialization.jsonObject(with: input) as? Object {
        result = Service().run(body)
    } else {
        result = ["ok": false, "data": ["error": "Requête JSON invalide.", "code": "invalid"]]
    }
    guard let output = try? JSONSerialization.data(withJSONObject: result) else { exit(2) }
    FileHandle.standardOutput.write(output + Data([10]))
    exit(result["ok"] as? Bool == true ? 0 : 1)
}
