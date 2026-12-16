import Foundation
import Darwin

func transportTests() {
    test("USB : même adresse, bus distincts, session et descripteur de série") {
        let printer = USBDevice(vendor: 1, product: 2, address: 7, model: "TP85", serial: "A",
                                location: String(Int32(bitPattern: 0x81000000)), session: "42")
        try check(!printer.matches(bus: 1, address: 7, sessionID: 42, serialIndex: 1))
        try check(!printer.matches(bus: 129, address: 7, sessionID: 43, serialIndex: 1))
        try check(!printer.matches(bus: 129, address: 7, sessionID: 42, serialIndex: 0))
        try check(printer.matches(bus: 129, address: 7, sessionID: 42, serialIndex: 1))
        try check(printer.matches(bus: 129, address: 7, sessionID: 0, serialIndex: 1))
    }

    test("USB : repli IOKit et refus du partage si la session est perdue ou inconnue") {
        var lookups = 0
        let original = USBDevice.sessionToken(UInt64.max) { lookups += 1; return 10 }
        try check(original == String(UInt64.max) && lookups == 0)
        let token = USBDevice.sessionToken(nil) { 10 }
        let replacement = USBDevice.sessionToken(0) { 11 }
        try check(token == "registry:10" && replacement == "registry:11")
        try check(USBDevice.sessionToken(nil) { nil }.isEmpty && USBDevice.sessionToken(0) { 0 }.isEmpty)
        func printer(_ session: String) -> USBDevice {
            USBDevice(vendor: 1, product: 2, address: 7, model: "TP85", serial: "",
                      location: "4", session: session)
        }
        let selected = printer(token)
        var attached = selected
        let service = Service(devices: { [attached] })
        try check(try service.confirmedUSB(id: selected.id, session: token).session == token)
        try check(selected.matches(bus: 0, address: 7, sessionID: 0, serialIndex: 0))
        try check(!selected.matches(bus: 0, address: 7, sessionID: 10, serialIndex: 0))
        attached = printer(replacement)
        try rejects("changed") { _ = try service.confirmedUSB(id: selected.id, session: token) }
        attached = printer("")
        try rejects("changed") { _ = try service.confirmedUSB(id: selected.id, session: "") }
        try rejects("changed") { _ = try service.confirmedUSB(id: selected.id, session: "address:7") }
    }

    test("USB : envoi vide et reprise du seul reliquat, y compris sur timeout partiel") {
        var time = 0.0, data = [UInt8](), delays = [UInt32]()
        let clock = Timing(now: { time })
        let bulk: USBTransport.Bulk = { bytes, size, sent, timeout in
            delays.append(timeout)
            sent = min(2, size)
            data += UnsafeBufferPointer(start: bytes, count: Int(sent))
            time += 0.5
            return delays.count == 2 ? LIBUSB_ERROR_TIMEOUT.rawValue : 0
        }
        try USBTransport.send([], clock: clock, bulk: bulk)
        try USBTransport.send([1, 2, 3, 4, 5], clock: clock, bulk: bulk)
        try check(data == [1, 2, 3, 4, 5] && delays == [3000, 2500, 2000])
    }

    test("USB : timeout après transmission complète, sans double envoi") {
        for fragmented in [false, true] {
            var data = [UInt8](), calls = 0
            try USBTransport.send([1, 2, 3]) { bytes, size, sent, _ in
                calls += 1
                sent = fragmented && calls == 1 ? 1 : size
                data += UnsafeBufferPointer(start: bytes, count: Int(sent))
                return LIBUSB_ERROR_TIMEOUT.rawValue
            }
            try check(data == [1, 2, 3] && calls == (fragmented ? 2 : 1))
        }
    }

    test("USB : arrêt sans progression, sur erreur incertaine ou à échéance") {
        for (result, progress, code): (Int32, Int32, String) in [
            (0, 0, "usb"), (0, 3, "usb"), (LIBUSB_ERROR_INTERRUPTED.rawValue, 1, "usb"),
            (LIBUSB_ERROR_TIMEOUT.rawValue, 0, "timeout"), (LIBUSB_ERROR_TIMEOUT.rawValue, -1, "timeout"),
            (LIBUSB_ERROR_TIMEOUT.rawValue, 3, "timeout"), (0, 1, "timeout")
        ] {
            var time = 0.0, calls = 0
            try rejects(code) {
                try USBTransport.send([1, 2], clock: Timing(now: { time })) { _, _, sent, _ in
                    calls += 1
                    time += 3
                    sent = progress
                    return result
                }
            }
            try check(calls == 1)
        }
    }

    test("USB : lecture interrompue, délai borné et données partielles") {
        var time = 0.0, delays = [UInt32]()
        let bytes = try USBTransport.receive(milliseconds: Int.max, clock: Timing(now: { time })) { data, _, n, timeout in
            delays.append(timeout)
            time += 1
            if delays.count == 1 { return LIBUSB_ERROR_INTERRUPTED.rawValue }
            data[0] = 4
            n = 1
            return LIBUSB_ERROR_TIMEOUT.rawValue
        }
        try check(delays == [UInt32.max, UInt32.max - 1000] && bytes == [4])
        let empty = try USBTransport.receive(milliseconds: -1, clock: Timing(now: { time })) { _, _, _, timeout in
            delays.append(timeout)
            time += 1
            return LIBUSB_ERROR_INTERRUPTED.rawValue
        }
        try check(empty.isEmpty && delays.last == 1)
    }

    test("TCP : interruptions de poll, course après disponibilité et échéance unique") {
        var time = 0.0, delays = [Int32]()
        var errors = [EINTR, EAGAIN, EWOULDBLOCK]
        let n = try TCPTransport.perform(until: 2, clock: Timing(now: { time }), wait: { timeout in
            delays.append(timeout)
            time += 0.25
            return delays.count == 1 ? (-1, EINTR) : (1, 0)
        }, operation: {
            errors.isEmpty ? (7, 0) : (-1, errors.removeFirst())
        })
        try check(delays == [2000, 1750, 1500, 1250, 1000] && n == 7)
        time = 0
        let expired = try TCPTransport.perform(until: 0.0001, clock: Timing(now: { time }), wait: { timeout in
            try check(timeout == 1)
            time += 0.001
            return (-1, EINTR)
        }, operation: { (7, 0) })
        try check(expired == nil)
    }

    test("TCP : événement à l’échéance traité une fois, sans délai supplémentaire") {
        for error in [0, EAGAIN, EINTR] {
            var time = 0.0, calls = 0
            let n = try TCPTransport.perform(until: 1, clock: Timing(now: { time }), wait: { _ in
                time = 1.001
                return (1, 0)
            }, operation: {
                calls += 1
                return error == 0 ? (4, 0) : (-1, error)
            })
            try check(calls == 1 && n == (error == 0 ? 4 : nil))
        }
        let expired = try TCPTransport.perform(until: 1, clock: Timing(now: { 1 }), sending: true,
                                              wait: { _ in throw Failure("poll tardif") }, operation: { (1, 0) })
        try check(expired == nil)
    }

    test("TCP : sondage immédiat repris après EINTR sur poll") {
        var polls = 0
        let n = try TCPTransport.perform(until: nil, wait: { timeout in
            polls += 1
            try check(timeout == 0 && polls <= 2)
            return polls == 1 ? (-1, EINTR) : (1, 0)
        }, operation: { (4, 0) })
        try check(n == 4 && polls == 2)
    }

    test("TCP : lecture immédiate reprise après EINTR sur recv") {
        var reads = 0
        let n = try TCPTransport.perform(until: nil, wait: { timeout in
            try check(timeout == 0 && reads < 2)
            return (1, 0)
        }, operation: {
            reads += 1
            return reads == 1 ? (-1, EINTR) : (4, 0)
        })
        try check(n == 4 && reads == 2)
    }

    test("TCP : aucun nouvel essai immédiat sur EAGAIN ou EWOULDBLOCK") {
        for error in [EAGAIN, EWOULDBLOCK] {
            for failPoll in [true, false] {
                var polls = 0, reads = 0
                let n = try TCPTransport.perform(until: nil, wait: { timeout in
                    polls += 1
                    try check(timeout == 0 && polls == 1)
                    return failPoll ? (-1, error) : (1, 0)
                }, operation: {
                    reads += 1
                    return (-1, error)
                })
                try check(n == nil && polls == 1 && reads == (failPoll ? 0 : 1))
            }
        }
    }

    test("TCP : lecture immédiate sur sockets locales, tampon vide, données et fermeture") {
        var pair = [Int32](repeating: -1, count: 2)
        try check(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { close(pair[0]); close(pair[1]) }
        try check(fcntl(pair[0], F_SETFL, O_NONBLOCK) == 0)
        try check(try TCPTransport.read(fd: pair[0], milliseconds: 0).isEmpty)
        var byte: UInt8 = 42
        try check(send(pair[1], &byte, 1, 0) == 1)
        try check(try TCPTransport.read(fd: pair[0], milliseconds: 0) == [42])
        try check(try TCPTransport.read(fd: pair[0], milliseconds: -1).isEmpty)
        try check(shutdown(pair[1], SHUT_WR) == 0)
        do {
            _ = try TCPTransport.read(fd: pair[0], milliseconds: 0)
            throw Failure("Fermeture ignorée")
        } catch let issue as Issue {
            try check(issue.code == "disconnected" && issue.message == "L’imprimante a fermé la connexion réseau.")
        }
    }

    test("TCP : diagnostic distinct sur échec fatal de send") {
        do {
            _ = try TCPTransport.perform(until: 1, clock: Timing(now: { 0 }), sending: true,
                                         wait: { _ in (1, 0) }, operation: { (-1, EPIPE) })
            throw Failure("Erreur d’envoi ignorée")
        } catch let issue as Issue {
            try check(issue.code == "disconnected" && issue.message == "Connexion réseau interrompue pendant l’envoi.")
        }
    }
}
