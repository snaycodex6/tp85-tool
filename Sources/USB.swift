import Foundation
import IOKit

/// IOKit lets us watch hot-plug events without claiming an interface or interrupting CUPS.
struct USBDevice {
    let vendor, product, address: Int
    let model, serial, location, session: String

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
            let session = (property("sessionID") as? NSNumber)?.stringValue ?? String(address)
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

    private func check(_ code: Int32) throws {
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
        try check(libusb_init_context(&context, nil, 0))
        var list: UnsafeMutablePointer<OpaquePointer?>?
        let count = libusb_get_device_list(context, &list)
        try check(Int32(count))
        defer { if let list { libusb_free_device_list(list, 1) } }
        for i in 0..<count {
            guard let candidate = list?[i], Int(libusb_get_device_address(candidate)) == device.address else { continue }
            var descriptor = libusb_device_descriptor()
            guard libusb_get_device_descriptor(candidate, &descriptor) == 0,
                  Int(descriptor.idVendor) == device.vendor, Int(descriptor.idProduct) == device.product else { continue }
            var config: UnsafeMutablePointer<libusb_config_descriptor>?
            try check(libusb_get_active_config_descriptor(candidate, &config))
            guard let config else { continue }
            defer { libusb_free_config_descriptor(config) }
            let interfaces = UnsafeBufferPointer(start: config.pointee.interface, count: Int(config.pointee.bNumInterfaces))
            for interface in interfaces {
                let alternatives = UnsafeBufferPointer(start: interface.altsetting, count: Int(interface.num_altsetting))
                for alt in alternatives where alt.bInterfaceClass == LIBUSB_CLASS_PRINTER.rawValue && alt.bAlternateSetting == 0 {
                    let endpoints = UnsafeBufferPointer(start: alt.endpoint, count: Int(alt.bNumEndpoints))
                    let bulk = endpoints.filter { ($0.bmAttributes & 3) == LIBUSB_TRANSFER_TYPE_BULK.rawValue }
                    guard let epIn = bulk.first(where: { $0.bEndpointAddress & 0x80 != 0 }),
                          let epOut = bulk.first(where: { $0.bEndpointAddress & 0x80 == 0 }) else { continue }
                    try check(libusb_open(candidate, &handle))
                    if !device.serial.isEmpty && descriptor.iSerialNumber != 0 {
                        var buffer = [UInt8](repeating: 0, count: 256)
                        let n = libusb_get_string_descriptor_ascii(handle, descriptor.iSerialNumber, &buffer, 256)
                        try check(n)
                        if String(decoding: buffer.prefix(Int(n)), as: UTF8.self) != device.serial {
                            libusb_close(handle)
                            handle = nil
                            break
                        }
                    }
                    let number = Int32(alt.bInterfaceNumber)
                    try check(libusb_claim_interface(handle, number))
                    claimed = number
                    input = epIn.bEndpointAddress
                    output = epOut.bEndpointAddress
                    return
                }
            }
        }
        throw Issue("Aucune interface d’impression USB bidirectionnelle disponible. Rebranchez l’imprimante.", "absent")
    }

    deinit {
        if let handle {
            if let claimed { libusb_release_interface(handle, claimed) }
            libusb_close(handle)
        }
        if let context { libusb_exit(context) }
    }

    func write(_ bytes: [UInt8]) throws {
        var buffer = bytes
        var sent: Int32 = 0
        let n = Int32(buffer.count)
        try check(libusb_bulk_transfer(handle, output, &buffer, n, &sent, 3000))
        guard sent == n else { throw Issue("Envoi USB incomplet. Vérifiez l’état avant de réessayer.", "usb") }
    }

    func read(milliseconds: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var received: Int32 = 0
        let result = libusb_bulk_transfer(handle, input, &buffer, 4096, &received, UInt32(max(1, milliseconds)))
        if result != LIBUSB_ERROR_TIMEOUT.rawValue { try check(result) }
        return Array(buffer.prefix(Int(received)))
    }
}
