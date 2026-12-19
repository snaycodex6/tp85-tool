import Foundation
import IOKit

/// IOKit lets us watch hot-plug events without claiming an interface or interrupting CUPS.
struct USBDevice {
    let vendor, product, address: Int
    let model, serial, location, session: String

    // A USB address is unique only within a bus. Darwin puts the bus in the
    // high byte of locationID, which IOKit may expose as a signed number.
    func matches(bus: UInt8, address: UInt8, sessionID: UInt, serialIndex: UInt8) -> Bool {
        guard let locationID = Int64(location),
              UInt32(truncatingIfNeeded: locationID) >> 24 == bus, self.address == address,
              serial.isEmpty || serialIndex != 0 else { return false }
        return sessionID == 0 || UInt(session) == sessionID
    }

    // A replug may reuse the same bus and address. The registry entry identifies
    // this attachment until reboot. An empty token disables credential sharing.
    static func sessionToken(_ sessionID: UInt64?, registryID: () -> UInt64?) -> String {
        if let sessionID, sessionID != 0 { return String(sessionID) }
        guard let entry = registryID(), entry != 0 else { return "" }
        return "registry:\(entry)"
    }

    var pair: String { String(format: "%04x:%04x", vendor, product) }
    var id: String { "\(pair)@\(location)#\(serial)" }
    var json: Object {
        ["id": id, "pair": pair, "name": model, "serial": serial,
         "session": session, "printer": true]
    }

    static func devices() throws -> [USBDevice] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS
        else { throw Issue("Impossible de consulter les périphériques USB du Mac.", "usb") }
        defer { IOObjectRelease(iterator) }
        var result: [USBDevice] = []
        while true {
            let item = IOIteratorNext(iterator)
            guard item != 0 else { break }
            defer { IOObjectRelease(item) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(item, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let vendor = property("idVendor") as? Int, let product = property("idProduct") as? Int,
                  let address = property("USB Address") as? Int, let location = property("locationID") as? NSNumber
            else { continue }
            let name = (property("USB Product Name") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = name.uppercased().filter { $0.isLetter || $0.isNumber }
            // Never send printer bytes to an arbitrary USB peripheral.
            guard (vendor == 0x20d1 && product == 0x7009) || normalized.contains("TP85") || normalized.contains("TP90")
            else { continue }
            let serial = property("USB Serial Number") as? String ?? property("kUSBSerialNumberString") as? String ?? ""
            let session = sessionToken((property("sessionID") as? NSNumber)?.uint64Value) {
                var entryID: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(item, &entryID) == KERN_SUCCESS else { return nil }
                return entryID
            }
            result.append(USBDevice(vendor: vendor, product: product, address: address,
                model: name.isEmpty ? "TP85 / TP90" : name, serial: serial,
                location: location.stringValue, session: session))
        }
        return result.sorted { $0.id < $1.id }
    }

    static func select(_ devices: [USBDevice], id: String, session: String = "") throws -> USBDevice {
        let matches = devices.filter { id.isEmpty || $0.id == id || $0.pair == id.lowercased() }
        guard !matches.isEmpty else { throw Issue("Imprimante USB absente. Vérifiez le câble, l’alimentation et l’autorisation de l’accessoire.", "absent") }
        guard matches.count == 1 else { throw Issue("Plusieurs imprimantes sont branchées. Sélectionnez celle à configurer.", "multiple") }
        let device = matches[0]
        guard session.isEmpty || device.session == session else {
            throw Issue("L’imprimante a été rebranchée. Relisez son état avant de continuer.", "changed")
        }
        return device
    }
}

final class USBTransport: Transport {
    private var context: OpaquePointer?
    private var handle: OpaquePointer?
    private var claimed: Int32?
    private var input: UInt8 = 0
    private var output: UInt8 = 0
    private let device: USBDevice
    var description: String { "USB · \(device.model)" }

    private static func check(_ code: Int32) throws {
        guard code < 0 else { return }
        switch code {
        case LIBUSB_ERROR_ACCESS.rawValue: throw Issue("Accès USB refusé. Autorisez l’accessoire sur ce Mac, puis rebranchez-le.", "access")
        case LIBUSB_ERROR_BUSY.rawValue: throw Issue("L’imprimante est occupée. Terminez les impressions et fermez les autres utilitaires.", "busy")
        case LIBUSB_ERROR_NO_DEVICE.rawValue: throw Issue("La liaison USB a été interrompue. Vérifiez le câble et l’alimentation.", "absent")
        case LIBUSB_ERROR_TIMEOUT.rawValue: throw Issue("L’imprimante USB n’a pas répondu à temps.", "timeout")
        default: throw Issue("Erreur USB \(code). Rebranchez l’imprimante et réessayez.", "usb")
        }
    }

    init(_ device: USBDevice) throws {
        self.device = device
        try Self.check(libusb_init_context(&context, nil, 0))
        var list: UnsafeMutablePointer<OpaquePointer?>?
        let count = libusb_get_device_list(context, &list)
        try Self.check(Int32(count))
        defer { if let list { libusb_free_device_list(list, 1) } }
        var failure: Error?
        for i in 0..<count {
            guard let candidate = list?[i] else { continue }
            do {
                if try claim(candidate) { return }
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
        throw Issue("Aucune interface d’impression USB bidirectionnelle disponible. Rebranchez l’imprimante.", "absent")
    }

    private func claim(_ candidate: OpaquePointer) throws -> Bool {
        var descriptor = libusb_device_descriptor()
        guard libusb_get_device_descriptor(candidate, &descriptor) == 0,
              Int(descriptor.idVendor) == device.vendor, Int(descriptor.idProduct) == device.product,
              device.matches(bus: libusb_get_bus_number(candidate), address: libusb_get_device_address(candidate),
                             sessionID: tp85_session_id(candidate), serialIndex: descriptor.iSerialNumber)
        else { return false }
        var config: UnsafeMutablePointer<libusb_config_descriptor>?
        try Self.check(libusb_get_active_config_descriptor(candidate, &config))
        guard let config else { return false }
        defer { libusb_free_config_descriptor(config) }
        var opened: OpaquePointer?
        try Self.check(libusb_open(candidate, &opened))
        guard let opened else { return false }
        defer { if handle == nil { libusb_close(opened) } }
        if !device.serial.isEmpty {
            var buffer = [UInt8](repeating: 0, count: 256)
            let n = libusb_get_string_descriptor_ascii(opened, descriptor.iSerialNumber, &buffer, 256)
            try Self.check(n)
            guard String(decoding: buffer.prefix(Int(n)), as: UTF8.self) == device.serial else { return false }
        }
        let interfaces = UnsafeBufferPointer(start: config.pointee.interface, count: Int(config.pointee.bNumInterfaces))
        for interface in interfaces {
            let alternatives = UnsafeBufferPointer(start: interface.altsetting, count: Int(interface.num_altsetting))
            for alt in alternatives where alt.bInterfaceClass == LIBUSB_CLASS_PRINTER.rawValue && alt.bAlternateSetting == 0 {
                let endpoints = UnsafeBufferPointer(start: alt.endpoint, count: Int(alt.bNumEndpoints))
                let bulk = endpoints.filter { ($0.bmAttributes & 3) == LIBUSB_TRANSFER_TYPE_BULK.rawValue }
                guard let epIn = bulk.first(where: { $0.bEndpointAddress & 0x80 != 0 }),
                      let epOut = bulk.first(where: { $0.bEndpointAddress & 0x80 == 0 }) else { continue }
                let number = Int32(alt.bInterfaceNumber)
                try Self.check(libusb_claim_interface(opened, number))
                handle = opened
                claimed = number
                input = epIn.bEndpointAddress
                output = epOut.bEndpointAddress
                return true
            }
        }
        return false
    }

    deinit {
        if let handle {
            if let claimed { libusb_release_interface(handle, claimed) }
            libusb_close(handle)
        }
        if let context { libusb_exit(context) }
    }

    typealias Bulk = (UnsafeMutablePointer<UInt8>, Int32, inout Int32, UInt32) -> Int32

    func write(_ bytes: [UInt8]) throws {
        try Self.send(bytes) { libusb_bulk_transfer(handle, output, $0, $1, &$2, $3) }
    }

    static func send(_ bytes: [UInt8], clock: Timing = Timing(), bulk: Bulk) throws {
        guard !bytes.isEmpty else { return }
        let end = clock.now() + 3
        var buffer = bytes
        try buffer.withUnsafeMutableBufferPointer { data in
            defer { _ = memset_s(data.baseAddress, data.count, 0, data.count) }
            var offset = 0
            while offset < data.count {
                let remaining = ceil((end - clock.now()) * 1000)
                guard remaining > 0 else { throw Issue("Délai d’envoi USB dépassé.", "timeout") }
                let size = Int32(clamping: data.count - offset)
                var sent: Int32 = 0
                let result = bulk(data.baseAddress!.advanced(by: offset), size, &sent, UInt32(clamping: Int64(remaining)))
                // A timeout can still report a partial or complete transfer.
                if result != LIBUSB_ERROR_TIMEOUT.rawValue || sent <= 0 || sent > size {
                    try check(result)
                }
                guard sent > 0, sent <= size else {
                    throw Issue("Envoi USB incomplet. Vérifiez l’état avant de réessayer.", "usb")
                }
                offset += Int(sent)
            }
        }
    }

    func read(milliseconds: Int) throws -> [UInt8] {
        try Self.receive(milliseconds: milliseconds) { libusb_bulk_transfer(handle, input, $0, $1, &$2, $3) }
    }

    static func receive(milliseconds: Int, clock: Timing = Timing(), bulk: Bulk) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var timeout = max(1, UInt32(clamping: milliseconds))
        let end = clock.now() + Double(timeout) / 1000
        while true {
            var received: Int32 = 0
            let result = bulk(&buffer, 4096, &received, timeout)
            if result != LIBUSB_ERROR_TIMEOUT.rawValue && result != LIBUSB_ERROR_INTERRUPTED.rawValue {
                try check(result)
            }
            guard received >= 0, received <= buffer.count else { throw Issue("Réponse USB invalide.", "usb") }
            guard result == LIBUSB_ERROR_INTERRUPTED.rawValue, received == 0 else {
                return Array(buffer.prefix(Int(received)))
            }
            let remaining = ceil((end - clock.now()) * 1000)
            guard remaining > 0 else { return [] }
            timeout = min(timeout, UInt32(clamping: Int(remaining)))
        }
    }
}
