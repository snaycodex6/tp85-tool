import Foundation

typealias Object = [String: Any]

struct Issue: LocalizedError {
    let message: String
    let code: String
    var errorDescription: String? { message }
    init(_ message: String, _ code: String = "invalid") {
        self.message = message
        self.code = code
    }
}

protocol Transport: AnyObject {
    var description: String { get }
    func write(_ bytes: [UInt8]) throws
    /// One packet, possibly empty. A timeout is not a disconnect.
    func read(milliseconds: Int) throws -> [UInt8]
}

struct Timing {
    var now: () -> Double = { ProcessInfo.processInfo.systemUptime }
    var sleep: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }
}

final class Printer {
    let transport: Transport
    let clock: Timing
    let log: (String) -> Void
    static let prefix = [UInt8]("\u{1b}\u{1c}& V1 ".utf8)

    init(_ transport: Transport, clock: Timing = Timing(), log: @escaping (String) -> Void = { _ in }) {
        self.transport = transport
        self.clock = clock
        self.log = log
    }

    // TP85H may return a stream of zero-length USB packets before and between payloads.
    // Wait for the first byte, then a terminator or a quiet interval, within a hard limit.
    func collect(timeout: Double, idle: Double = 0.18, scan: Bool = false, oneByte: Bool = false) throws -> [UInt8] {
        let deadline = clock.now() + timeout
        var quietUntil = deadline
        var bytes = [UInt8]()
        while true {
            let remaining = min(deadline, quietUntil) - clock.now()
            if remaining <= 0 { break }
            let packet = try transport.read(milliseconds: max(1, min(100, Int(remaining * 1000))))
            if packet.isEmpty {
                clock.sleep(min(0.012, remaining))
                continue
            }
            bytes += packet
            guard bytes.count <= 131072 else { throw Issue("La réponse de l’imprimante est trop longue.", "protocol") }
            if oneByte { break }
            if scan {
                // Some modules acknowledge the scan before sending the list.
                // A lone NUL can precede the actual scan by several seconds.
                // Some modules also NUL-terminate individual rows.
                if bytes.contains(9) { quietUntil = clock.now() + idle }
            } else {
                if bytes.last == 0 || bytes.suffix(2) == [13, 10] { break }
                quietUntil = clock.now() + idle
            }
        }
        return bytes
    }

    func drain() throws {
        let deadline = clock.now() + 0.45
        // An acknowledgement from the previous connection can arrive late after
        // a restart. Wait through several empty packets before the first command.
        var quietUntil = clock.now() + 0.115
        while clock.now() < quietUntil {
            guard clock.now() < deadline else { throw Issue("L’imprimante émet en continu. Réessayez après l’impression.", "busy") }
            if try transport.read(milliseconds: 25).isEmpty { clock.sleep(0.010) }
            else { quietUntil = clock.now() + 0.115 }
        }
    }

    static func validateName(_ name: String) throws {
        guard name.range(of: "^[A-Za-z0-9_]{1,64}\\z", options: .regularExpression) != nil
        else { throw Issue("Nom de commande invalide.") }
    }

    static func validateText(_ value: String, label: String, limit: Int = 255) throws {
        guard value.utf8.count <= limit, value.utf8.allSatisfy({ (32...126).contains($0) && $0 != 34 })
        else { throw Issue("\(label) doit comporter au plus \(limit) caractères ASCII, sans accent, guillemet double ni retour à la ligne.") }
    }

    func send(_ verb: String, _ name: String, _ value: String? = nil) throws {
        try Self.validateName(name)
        var text = "\(verb) \"\(name)\""
        if let value {
            try Self.validateText(value, label: "La valeur")
            text += " \"\(value)\""
        }
        // Never log values or raw packets (including password echoes).
        log("\(verb) \(name)")
        var frame = Self.prefix + text.utf8 + [13, 10]
        defer {
            if name.contains("password") {
                frame.withUnsafeMutableBytes { raw in
                    _ = memset_s(raw.baseAddress, raw.count, 0, raw.count)
                }
            }
        }
        try transport.write(frame)
    }

    static func decode(_ bytes: [UInt8]) -> String {
        String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }

    func response(timeout: Double = 1.4) throws -> String {
        let bytes = try collect(timeout: timeout)
        log("Réponse · \(bytes.count) octet(s)")
        return Self.decode(bytes).trimmingCharacters(in: CharacterSet(charactersIn: "\0\r\n"))
    }

    func get(_ name: String, timeout: Double = 1.0) throws -> String {
        try send("getval", name)
        return try response(timeout: timeout)
    }

    func action(_ name: String, timeout: Double = 9) throws -> String {
        try send("do", name)
        return try response(timeout: timeout)
    }

    func alive() throws -> Bool {
        try transport.write([0x10, 4, 1])
        let data = try collect(timeout: 1.2, oneByte: true)
        return !data.isEmpty
    }

    static func isOK(_ text: String) -> Bool {
        let parts = text.split(whereSeparator: { $0 == "\0" || $0.isWhitespace })
        return !parts.isEmpty && parts.allSatisfy { $0.uppercased() == "OK" }
    }
}
