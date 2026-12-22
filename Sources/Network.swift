import Foundation
import Darwin

/// A direct socket, with bounded connect/read/write times and no process-wide SIGPIPE.
final class TCPTransport: Transport {
    let description: String
    private let fd: Int32

    init(ip: String, port: Int, connectTimeout: Double = 3.5) throws {
        guard validIPv4(ip) || ip == "127.0.0.1", (1...65535).contains(port) else { throw Issue("Adresse IPv4 ou port invalide.") }
        description = "\(ip):\(port)"
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { throw Issue("Impossible d’ouvrir la connexion réseau.", "network") }
        fd = socketFD
        var yes: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, size) == 0,
              fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw Issue("La connexion réseau n’est pas disponible.", "network") }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr(ip)
        let connectError = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 ? 0 : errno
            }
        }
        if connectError != 0 {
            var code: Int32 = 0, length = size
            guard connectError == EINPROGRESS || connectError == EINTR,
                  try Self.wait(fd, POLLOUT, until: ProcessInfo.processInfo.systemUptime + connectTimeout, operation: { (1, 0) }) != nil,
                  getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &length) == 0, code == 0
            else { throw Issue("Imprimante injoignable. Vérifiez l’adresse, le port et l’accès au réseau local du Mac.", "network") }
        }
    }
    deinit { close(fd) }

    typealias IOResult = (count: Int, error: Int32)

    private static func wait(_ fd: Int32, _ events: Int32, until end: Double?,
                             operation: () -> IOResult) throws -> Int? {
        try perform(until: end, sending: events == POLLOUT, wait: { timeout in
            var item = pollfd(fd: fd, events: Int16(events), revents: 0)
            let result = poll(&item, 1, timeout)
            let error = result < 0 ? errno : 0
            if result > 0 && item.revents & Int16(POLLNVAL) != 0 {
                throw Issue("Connexion réseau interrompue.", "disconnected")
            }
            return (Int(result), error)
        }, operation: operation)
    }

    // An immediate poll retries only on EINTR. For timed operations, honor
    // readiness even at the deadline, but never start another wait after it.
    static func perform(until end: Double?, clock: Timing = Timing(), sending: Bool = false,
                        wait: (Int32) throws -> IOResult, operation: () -> IOResult) throws -> Int? {
        while true {
            var timeout: Int32 = 0
            if let end {
                let remaining = ceil((end - clock.now()) * 1000)
                guard remaining > 0 else { return nil }
                timeout = Int32(min(Double(Int32.max), remaining))
            }
            let ready = try wait(timeout)
            if ready.count == 0 { return nil }
            let result = ready.count < 0 ? ready : operation()
            if result.count < 0 {
                if result.error == EINTR { continue }
                if result.error == EAGAIN || result.error == EWOULDBLOCK {
                    guard end != nil else { return nil }
                    continue
                }
                if ready.count < 0 { throw Issue("Connexion réseau interrompue.", "disconnected") }
            }
            guard result.count > 0 else {
                throw Issue(sending ? "Connexion réseau interrompue pendant l’envoi." :
                                      "L’imprimante a fermé la connexion réseau.", "disconnected")
            }
            return result.count
        }
    }

    func write(_ bytes: [UInt8]) throws {
        let end = ProcessInfo.processInfo.systemUptime + 3
        try bytes.withUnsafeBytes { data in
            var offset = 0
            while offset < data.count {
                guard let n = try Self.wait(fd, POLLOUT, until: end, operation: {
                    let sent = send(fd, data.baseAddress?.advanced(by: offset), data.count - offset, 0)
                    return (sent, sent < 0 ? errno : 0)
                }) else { throw Issue("Délai d’envoi dépassé.", "timeout") }
                offset += n
            }
        }
    }

    func read(milliseconds: Int) throws -> [UInt8] {
        try Self.read(fd: fd, milliseconds: milliseconds)
    }

    static func read(fd: Int32, milliseconds: Int) throws -> [UInt8] {
        let end = milliseconds > 0 ? ProcessInfo.processInfo.systemUptime + Double(Int32(clamping: milliseconds)) / 1000 : nil
        var buffer = [UInt8](repeating: 0, count: 4096)
        guard let n = try wait(fd, POLLIN, until: end, operation: {
            buffer.withUnsafeMutableBytes { data in
                let received = recv(fd, data.baseAddress, data.count, 0)
                return (received, received < 0 ? errno : 0)
            }
        }) else { return [] }
        return Array(buffer.prefix(n))
    }
}

/// A printer may accept jobs on 9100 without returning HPRT values over TCP.
/// Check only the address read via USB. A listening port by itself is insufficient.
enum PrinterLink {
    static func local(_ ip: String) -> Bool {
        guard validIPv4(ip) else { return false }
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && (parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) ||
            (parts[0] == 192 && parts[1] == 168))
    }

    static func probe(_ ip: String, _ expectedID: String) -> String {
        guard local(ip) else { return "unknown" }
        do {
            let link = try TCPTransport(ip: ip, port: 9100, connectTimeout: 2)
            guard !expectedID.isEmpty else { return "reachable" }
            let printer = Printer(link)
            guard let actual = try? printer.escposSerial(), !actual.isEmpty else { return "reachable" }
            return actual == expectedID ? "connected" : "different"
        } catch { return "unreachable" }
    }
}

/// Bonjour advertises printer services without connecting to unrelated LAN hosts.
final class Discovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private var services: [NetService] = []
    private var found: [Object] = []
    private var failed = false

    func search() throws -> [Object] {
        let browser = NetServiceBrowser()
        browser.delegate = self
        browser.searchForServices(ofType: "_pdl-datastream._tcp.", inDomain: "local.")
        defer {
            browser.stop()
            for service in services { service.stop() }
        }
        let end = Date().addingTimeInterval(3)
        while Date() < end && !failed { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        if failed { throw Issue("Recherche Bonjour indisponible. Autorisez le réseau local ou entrez l’adresse IP.", "network") }
        return found
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        failed = true
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 2)
    }
    func netServiceDidResolveAddress(_ sender: NetService) {
        for data in sender.addresses ?? [] where data.count >= MemoryLayout<sockaddr_in>.size {
            let address = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
            guard address.sin_family == AF_INET else { continue }
            var v4 = address.sin_addr
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &v4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let ip = String(cString: buffer)
            guard validIPv4(ip), (1...65535).contains(sender.port) else { continue }
            if !found.contains(where: { $0.text("ip") == ip && $0["port"] as? Int == sender.port }) {
                found.append(["name": sender.name, "ip": ip, "port": sender.port])
            }
        }
    }
}
