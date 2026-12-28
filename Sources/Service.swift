import Foundation

/// Shared by the macOS window and the JSON command-line entry point. The UI
/// dispatches all calls on a single queue, off the main thread.
final class Service {
    typealias Open = (Object, USBDevice?) throws -> Transport
    private let devices: () throws -> [USBDevice]
    private let open: Open
    private let clock: Timing
    private let probe: (String, String) -> String

    init(clock: Timing = Timing(), devices: @escaping () throws -> [USBDevice] = USBDevice.devices,
         open: @escaping Open = Service.openTransport, probe: @escaping (String, String) -> String = PrinterLink.probe) {
        self.clock = clock
        self.devices = devices
        self.open = open
        self.probe = probe
    }

    private static func openTransport(_ request: Object, _ usb: USBDevice?) throws -> Transport {
        if let usb { return try USBTransport(usb) }
        guard let port = Int(request.text("port", "9100")) else { throw Issue("Port réseau invalide.") }
        return try TCPTransport(ip: request.text("ip"), port: port)
    }

    // Window-only operations. Deliberately unreachable from run() and --request.
    func confirmedUSB(id: String, session: String) throws -> USBDevice {
        guard !id.isEmpty, !session.isEmpty,
              let selected = try? USBDevice.select(devices(), id: id, session: session),
              selected.id == id else {
            throw Issue("L’imprimante USB a changé. Vérifiez la sélection.", "changed")
        }
        return selected
    }

    func applyComputerWiFi(_ plan: WiFiPlan, to device: USBDevice, beforeWrite: () throws -> Void) throws -> Object {
        let printer = Printer(try open(["mode": "usb"], device), clock: clock)
        try printer.drain()
        return try printer.apply(plan, beforeWrite: beforeWrite)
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

    // HPRT POS internal buzzer after a cut. Never drive an external drawer.
    static func receiptCommand(_ body: Object) throws -> [UInt8] {
        func parameter(_ key: String, _ max: UInt8 = 255) throws -> UInt8 {
            let text = body.text(key)
            guard let value = UInt8(text), value > 0, value <= max, String(value) == text else {
                throw Issue("Paramètre de signal sonore invalide.")
            }
            return value
        }
        switch body.text("setting") {
        case "silent": return [0x1b, 0x65, 0]
        case "beep":
            return try [0x1b, 0x65, 1, 0x12, 0x28, 0x41, 5, 0, 0x61, 0x64,
                        parameter("count"), parameter("duration"), parameter("interval")]
        case "volume": return try [0x12, 0x10, parameter("level", 4)]
        default: throw Issue("Réglage d’impression inconnu.")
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
        case "network_port", "status", "info", "verify", "scan", "test", "config_page", "identify": break
        case "receipt_settings", "wifi", "ap", "switch", "wifi_default", "raw_set", "raw_do":
            guard request["confirmed"] as? Bool == true else { throw Issue("Confirmez cette opération sur l’imprimante.", "confirmation") }
        case "raw_get": break
        default: throw Issue("Action inconnue.")
        }
        let plan = ["wifi", "ap"].contains(action) ? try WiFiPlan(request, ap: action == "ap") : nil
        let name = request.text("name")
        if action.hasPrefix("raw_") {
            try Printer.validateName(name)
            if action == "raw_get" && ["password", "passphrase", "pwd", "key", "secret", "psk", "token"].contains(where: { name.lowercased().contains($0) }) {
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
        if action == "network_port" && (usb != nil || !request.text("serial").isEmpty) {
            throw Issue("Choisissez une nouvelle adresse réseau.")
        }
        let receipt = action == "receipt_settings" ? try Self.receiptCommand(request) : nil
        let transport = try open(request, usb)
        if action == "network_port" { return ["port_only": true, "via": transport.description] }
        let p = Printer(transport, clock: clock, log: log)
        try p.drain()
        let expectedSerial = request.text("serial")
        let mismatch = Issue("Le numéro de série à cette adresse ne correspond pas à l’imprimante choisie.", "changed")
        // The printer's ESC/POS ID can differ from its HPRT serial. Compare
        // like with like, never a prefix, and only for this read-only test.
        if action == "identify" {
            let id = request.text("escpos_serial")
            guard usb == nil, !id.isEmpty || !expectedSerial.isEmpty else { throw Issue("Numéro de série manquant.") }
            if !id.isEmpty {
                let actual = try p.escposSerial()
                if !actual.isEmpty {
                    guard actual == id else { throw mismatch }
                    return ["matched": true, "via": "escpos"]
                }
            }
        }
        if usb == nil && !expectedSerial.isEmpty {
            let serial = try p.get("serial_no").trimmingCharacters(in: .whitespacesAndNewlines)
            if !serial.isEmpty && serial != expectedSerial { throw mismatch }
            if serial.isEmpty && action != "identify" { throw Issue("Le numéro de série réseau est indisponible.", "changed") }
            if action == "identify" && !serial.isEmpty { return ["matched": true, "via": "serial"] }
        }
        if let receipt {
            try transport.write(receipt)
            return ["acknowledged": false, "message": "Commande envoyée sans confirmation. Vérifiez le prochain ticket coupé."]
        }
        switch action {
        case "identify":
            throw Issue("L’adresse de l’imprimante répond sur le port d’impression, sans transmettre de numéro de série.", "unverified")
        case "status", "info", "verify":
            let links = request["links"] as? Bool == true
            var info = try p.snapshot(usb: usb, extended: action == "info", verifying: action == "verify", links: links)
            if action == "verify" {
                let proof = try Printer.verify(info, expected: request["expected"] as? [String: String] ?? [:])
                info.merge(proof) { _, value in value }
            }
            if links, usb != nil, info.text("mode") == "client", PrinterLink.local(info.text("ip")),
               action != "verify" || info["verified"] as? Bool == true {
                info["wifi_link"] = probe(info.text("ip"), info.text("escpos_serial"))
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
        case "config_page", "wifi_default":
            let reset = action == "wifi_default"
            let label = reset ? "Réinitialisation Wi-Fi" : "Page de configuration"
            // Firmware spelling. Only a disconnect after a complete write can indicate a restart.
            try p.send("do", reset ? "wifi_default" : "configguration_page")
            let reply: String
            do { reply = try p.response(timeout: 3) }
            catch let issue as Issue where reset && ["absent", "disconnected"].contains(issue.code) {
                return ["acknowledged": false, "message": "Réinitialisation Wi-Fi demandée sans confirmation. Connexion interrompue, redémarrage possible."]
            }
            guard reply.isEmpty || Printer.isOK(reply) else { throw Issue("\(label) refusée par l’imprimante.", "refused") }
            return ["acknowledged": !reply.isEmpty,
                    "message": reply.isEmpty ? "\(label) demandée sans confirmation." : "\(label) demandée. Commande acceptée."]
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

private func readRequest() throws -> Object? {
    let limit = 32768
    var input = Data()
    while input.count <= limit {
        guard let chunk = try FileHandle.standardInput.read(upToCount: limit + 1 - input.count),
              !chunk.isEmpty else { return try JSONSerialization.jsonObject(with: input) as? Object }
        input.append(chunk)
    }
    return nil
}

func commandMode() {
    var result: Object
    if let body = try? readRequest() {
        result = Service().run(body)
    } else {
        result = ["ok": false, "data": ["error": "Requête JSON invalide.", "code": "invalid"]]
    }
    guard let output = try? JSONSerialization.data(withJSONObject: result) else { exit(2) }
    FileHandle.standardOutput.write(output + Data([10]))
    exit(result["ok"] as? Bool == true ? 0 : 1)
}
