import Foundation
import Darwin

/// A direct socket, with bounded connect/read/write times and no process-wide SIGPIPE.
final class TCPTransport: Transport {
    let description: String
    private let fd: Int32

    init(ip: String, port: Int) throws {
        guard validIPv4(ip) || ip == "127.0.0.1", (1...65535).contains(port) else { throw Issue("Adresse IPv4 ou port invalide.") }
        description = "\(ip):\(port)"
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { throw Issue("Impossible d’ouvrir la connexion réseau.", "network") }
        fd = socketFD
        var yes: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, size) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Issue("La connexion réseau n’est pas disponible.", "network") }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr(ip)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if result != 0 {
            var code: Int32 = 0, length = size
            guard errno == EINPROGRESS, try ready(POLLOUT, 3500),
                  getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &length) == 0, code == 0
            else { throw Issue("Imprimante injoignable. Vérifiez l’adresse, le port et l’accès au réseau local du Mac.", "network") }
        }
    }
    deinit { close(fd) }

    private func ready(_ events: Int32, _ milliseconds: Int) throws -> Bool {
        var item = pollfd(fd: fd, events: Int16(events), revents: 0)
        let r = poll(&item, 1, Int32(milliseconds))
        if r < 0 && errno != EINTR { throw Issue("Connexion réseau interrompue.", "disconnected") }
        return r > 0
    }

    func write(_ bytes: [UInt8]) throws {
        var offset = 0
        let end = ProcessInfo.processInfo.systemUptime + 3
        while offset < bytes.count {
            let remaining = Int((end - ProcessInfo.processInfo.systemUptime) * 1000)
            guard remaining > 0, try ready(POLLOUT, remaining) else { throw Issue("Délai d’envoi dépassé.", "timeout") }
            let n = bytes.withUnsafeBytes { send(fd, $0.baseAddress?.advanced(by: offset), bytes.count - offset, 0) }
            guard n > 0 else { throw Issue("Connexion réseau interrompue pendant l’envoi.", "disconnected") }
            offset += n
        }
    }

    func read(milliseconds: Int) throws -> [UInt8] {
        guard try ready(POLLIN, milliseconds) else { return [] }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = recv(fd, &buffer, 4096, 0)
        if n < 0 && (errno == EWOULDBLOCK || errno == EINTR) { return [] }
        guard n > 0 else { throw Issue("L’imprimante a fermé la connexion réseau.", "disconnected") }
        return Array(buffer.prefix(n))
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
            if !found.contains(where: { $0.text("ip") == ip }) {
                found.append(["name": sender.name, "ip": ip, "port": sender.port])
            }
        }
    }
}
