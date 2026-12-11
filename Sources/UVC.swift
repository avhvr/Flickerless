//
//  UVC.swift
//  Flickerless
//
//  Minimal UVC (USB Video Class) access, adapted from CameraController's UVC module
//  (https://github.com/Itaybre/CameraController, GPL-3.0). Only what is needed to
//  read and write the Processing Unit "Power Line Frequency" (anti-flicker) control.
//

import Foundation
import AVFoundation
import IOKit
import IOKit.usb

// MARK: - IOKit plug-in UUIDs (same values as CameraController/UVC/Helpers/LibConstants.swift)

let kPLF_USBDeviceUserClientTypeID = CFUUIDGetConstantUUIDWithBytes(
    kCFAllocatorDefault, 0x9d, 0xc7, 0xb7, 0x80, 0x9e, 0xc0, 0x11, 0xD4,
    0xa5, 0x4f, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)!
let kPLF_USBDeviceInterfaceID = CFUUIDGetConstantUUIDWithBytes(
    kCFAllocatorDefault, 0x5c, 0x81, 0x87, 0xd0, 0x9e, 0xf3, 0x11, 0xD4,
    0x8b, 0x45, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)!
let kPLF_USBInterfaceInterfaceID = CFUUIDGetConstantUUIDWithBytes(
    kCFAllocatorDefault, 0x73, 0xc9, 0x7a, 0xe8, 0x9e, 0xf3, 0x11, 0xD4,
    0xb1, 0xd0, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)!
let kPLF_CFPlugInInterfaceID = CFUUIDGetConstantUUIDWithBytes(
    kCFAllocatorDefault, 0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4,
    0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F)!
let kPLF_USBInterfaceUserClientTypeID = CFUUIDGetConstantUUIDWithBytes(
    kCFAllocatorDefault, 0x2d, 0x97, 0x86, 0xc6, 0x9e, 0xf3, 0x11, 0xD4,
    0xad, 0x51, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)!

typealias USBDeviceIF = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface>>
typealias USBInterfaceIF = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface190>>

// MARK: - Power line values (UVC 1.1 spec, PU_POWER_LINE_FREQUENCY_CONTROL)

enum PowerLine: Int, CaseIterable, Identifiable {
    case off = 0
    case hz50 = 1
    case hz60 = 2
    case auto = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .off: return "Off"
        case .hz50: return "50 Hz"
        case .hz60: return "60 Hz"
        case .auto: return "Auto"
        }
    }

    static func label(for raw: Int) -> String {
        PowerLine(rawValue: raw)?.label ?? "unknown (\(raw))"
    }

    init?(argument: String) {
        switch argument.lowercased() {
        case "0", "off", "disabled": self = .off
        case "50", "50hz", "1": self = .hz50
        case "60", "60hz", "2": self = .hz60
        case "auto", "3": self = .auto
        default: return nil
        }
    }
}

enum UVCError: LocalizedError {
    case notUVC(String)
    case usbDeviceNotFound
    case pluginFailed
    case descriptorUnavailable
    case noProcessingUnit
    case noControlInterface
    case request(IOReturn)

    var errorDescription: String? {
        switch self {
        case .notUVC(let model): return "Not a USB (UVC) camera: \(model)"
        case .usbDeviceNotFound: return "USB device for this camera not found in IORegistry"
        case .pluginFailed: return "Could not open the USB device interface"
        case .descriptorUnavailable: return "Could not read the USB configuration descriptor"
        case .noProcessingUnit: return "Camera exposes no UVC Processing Unit"
        case .noControlInterface: return "Camera exposes no UVC VideoControl interface"
        case .request(let code): return String(format: "USB control request failed (0x%08x)", UInt32(bitPattern: code))
        }
    }
}

private func queryPlugin<T>(service: io_service_t, type: CFUUID, iid: CFUUID) -> UnsafeMutablePointer<UnsafeMutablePointer<T>>? {
    var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
    var score: Int32 = 0
    let kr = IOCreatePlugInInterfaceForService(service, type, kPLF_CFPlugInInterfaceID, &plugin, &score)
    guard kr == KERN_SUCCESS, let plugin = plugin, let vtable = plugin.pointee else { return nil }
    defer { _ = vtable.pointee.Release(plugin) }
    var out: LPVOID?
    let hr = vtable.pointee.QueryInterface(plugin, CFUUIDGetUUIDBytes(iid), &out)
    guard hr == 0, let out = out else { return nil }
    return out.assumingMemoryBound(to: UnsafeMutablePointer<T>.self)
}

// MARK: - Camera

/// What the enforcer needs from a camera. UVCCamera is the real one; tests use a fake.
protocol PowerLineControl: AnyObject {
    func getPowerLine() throws -> Int
    func setPowerLine(_ value: Int) throws
}

final class UVCCamera: PowerLineControl {
    let name: String
    let uniqueID: String
    let vendorID: Int
    let productID: Int
    let processingUnitID: Int
    let interfaceNumber: Int
    /// From the Processing Unit descriptor's bmControls (bit D10). nil if the descriptor was too short to tell.
    let advertisesPowerLine: Bool?

    private let interface: USBInterfaceIF
    private var powerLineLength = 1   // spec says 1 byte; some cameras want 2

    init(device: AVCaptureDevice) throws {
        name = device.localizedName
        uniqueID = device.uniqueID
        let ids = try UVCCamera.parseModelID(device.modelID)
        vendorID = ids.0
        productID = ids.1

        let service = try UVCCamera.findService(for: device, vendorID: ids.0, productID: ids.1)
        defer { IOObjectRelease(service) }

        guard let dev: USBDeviceIF = queryPlugin(service: service,
                                                 type: kPLF_USBDeviceUserClientTypeID,
                                                 iid: kPLF_USBDeviceInterfaceID) else {
            throw UVCError.pluginFailed
        }
        defer { _ = dev.pointee.pointee.Release(dev) }

        var config: IOUSBConfigurationDescriptorPtr?
        guard dev.pointee.pointee.GetConfigurationDescriptorPtr(dev, 0, &config) == kIOReturnSuccess,
              let config = config else {
            throw UVCError.descriptorUnavailable
        }
        guard let parsed = UVCCamera.parseDescriptor(config) else { throw UVCError.noProcessingUnit }
        processingUnitID = parsed.unit
        interfaceNumber = parsed.interface
        advertisesPowerLine = parsed.powerLineBit

        var request = IOUSBFindInterfaceRequest(bInterfaceClass: 0x0E,          // Video
                                                bInterfaceSubClass: 0x01,       // VideoControl
                                                bInterfaceProtocol: UInt16(kIOUSBFindInterfaceDontCare),
                                                bAlternateSetting: UInt16(kIOUSBFindInterfaceDontCare))
        var iterator: io_iterator_t = 0
        guard dev.pointee.pointee.CreateInterfaceIterator(dev, &request, &iterator) == kIOReturnSuccess else {
            throw UVCError.noControlInterface
        }
        defer { IOObjectRelease(iterator) }

        var found: USBInterfaceIF?
        var candidate = IOIteratorNext(iterator)
        while candidate != 0 {
            if found == nil {
                found = queryPlugin(service: candidate,
                                    type: kPLF_USBInterfaceUserClientTypeID,
                                    iid: kPLF_USBInterfaceInterfaceID)
            }
            IOObjectRelease(candidate)
            candidate = IOIteratorNext(iterator)
        }
        guard let intf = found else { throw UVCError.noControlInterface }
        interface = intf
    }

    deinit { _ = interface.pointee.pointee.Release(interface) }

    // MARK: Power line frequency

    func getPowerLine() throws -> Int {
        do {
            return try control(get: 0x81, length: powerLineLength)
        } catch {
            let other = powerLineLength == 1 ? 2 : 1
            let value = try control(get: 0x81, length: other)
            powerLineLength = other
            return value
        }
    }

    func setPowerLine(_ value: Int) throws {
        do {
            try control(set: value, length: powerLineLength)
        } catch {
            let other = powerLineLength == 1 ? 2 : 1
            try control(set: value, length: other)
            powerLineLength = other
        }
    }

    /// (min, max, default) as reported by the camera. Any of them may be nil if the camera rejects the query.
    func powerLineRange() -> (min: Int?, max: Int?, def: Int?) {
        (try? control(get: 0x82, length: powerLineLength),
         try? control(get: 0x83, length: powerLineLength),
         try? control(get: 0x87, length: powerLineLength))
    }

    // MARK: Low level

    private static let powerLineSelector = 0x05

    @discardableResult
    private func control(get code: UInt8, length: Int) throws -> Int {
        try perform(requestType: 0xA1, code: code, length: length, value: 0)
    }

    private func control(set value: Int, length: Int) throws {
        _ = try perform(requestType: 0x21, code: 0x01, length: length, value: value)
    }

    private func perform(requestType: UInt8, code: UInt8, length: Int, value: Int) throws -> Int {
        var buffer = [UInt8](repeating: 0, count: 8)
        for i in 0..<length { buffer[i] = UInt8((value >> (8 * i)) & 0xFF) }
        let wValue = UInt16(UVCCamera.powerLineSelector << 8)
        let wIndex = UInt16((processingUnitID << 8) | interfaceNumber)
        let intf = interface

        let result: IOReturn = buffer.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> IOReturn in
            var req = IOUSBDevRequest(bmRequestType: requestType,
                                      bRequest: code,
                                      wValue: wValue,
                                      wIndex: wIndex,
                                      wLength: UInt16(length),
                                      pData: raw.baseAddress,
                                      wLenDone: 0)
            if #available(macOS 12.0, *) {
                return intf.pointee.pointee.ControlRequest(intf, 0, &req)
            }
            // Same as CameraController on older macOS: the interface has to be opened first.
            guard intf.pointee.pointee.USBInterfaceOpenSeize(intf) == kIOReturnSuccess else { return IOReturn(bitPattern: 0xE00002CD) }
            let r = intf.pointee.pointee.ControlRequest(intf, 0, &req)
            _ = intf.pointee.pointee.USBInterfaceClose(intf)
            return r
        }
        guard result == kIOReturnSuccess else { throw UVCError.request(result) }

        var out = 0
        for i in 0..<length { out |= Int(buffer[i]) << (8 * i) }
        return out
    }

    // MARK: Discovery helpers

    static func parseModelID(_ modelID: String) throws -> (Int, Int) {
        // "UVC Camera VendorID_1234 ProductID_5678"
        let regex = try NSRegularExpression(pattern: "VendorID_([0-9]+).*ProductID_([0-9]+)")
        let range = NSRange(modelID.startIndex..., in: modelID)
        guard let match = regex.firstMatch(in: modelID, range: range),
              let vRange = Range(match.range(at: 1), in: modelID),
              let pRange = Range(match.range(at: 2), in: modelID),
              let vendor = Int(modelID[vRange]), let product = Int(modelID[pRange]) else {
            throw UVCError.notUVC(modelID)
        }
        return (vendor, product)
    }

    private static func findService(for device: AVCaptureDevice, vendorID: Int, productID: Int) throws -> io_service_t {
        let uid = device.uniqueID.lowercased()
        for className in ["IOUSBHostDevice", "IOUSBDevice"] {
            let dict = IOServiceMatching(className) as NSMutableDictionary
            dict["idVendor"] = vendorID
            dict["idProduct"] = productID
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, dict, &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }

            var fallback: io_service_t = 0
            var service = IOIteratorNext(iterator)
            while service != 0 {
                // AVCaptureDevice.uniqueID starts with the hex locationID of the USB device.
                if let loc = IORegistryEntryCreateCFProperty(service, "locationID" as CFString,
                                                              kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int,
                   uid.hasPrefix("0x" + String(loc, radix: 16)) {
                    if fallback != 0 { IOObjectRelease(fallback) }
                    return service
                }
                if fallback == 0 { fallback = service } else { IOObjectRelease(service) }
                service = IOIteratorNext(iterator)
            }
            if fallback != 0 { return fallback }
        }
        throw UVCError.usbDeviceNotFound
    }

    /// Walks the raw configuration descriptor and returns the first Processing Unit inside a VideoControl interface.
    private static func parseDescriptor(_ config: IOUSBConfigurationDescriptorPtr) -> (unit: Int, interface: Int, powerLineBit: Bool?)? {
        let total = Int(UInt16(littleEndian: config.pointee.wTotalLength))
        let raw = UnsafeRawPointer(config).assumingMemoryBound(to: UInt8.self)
        return parseDescriptor(bytes: Array(UnsafeBufferPointer(start: raw, count: total)))
    }

    /// Same as above, on a copy of the descriptor bytes (also used by the unit tests).
    static func parseDescriptor(bytes: [UInt8]) -> (unit: Int, interface: Int, powerLineBit: Bool?)? {
        let total = bytes.count
        var offset = 0
        var currentClass = -1, currentSubclass = -1, currentInterface = -1
        while offset + 2 <= total {
            let length = Int(bytes[offset])
            guard length >= 2, offset + length <= total else { break }
            let type = bytes[offset + 1]

            if type == 0x04, length >= 9 {                       // INTERFACE
                currentInterface = Int(bytes[offset + 2])
                currentClass = Int(bytes[offset + 5])
                currentSubclass = Int(bytes[offset + 6])
            } else if type == 0x24, length >= 4,                 // CS_INTERFACE
                      currentClass == 0x0E, currentSubclass == 0x01,
                      bytes[offset + 2] == 0x05 {                 // VC_PROCESSING_UNIT
                let unitID = Int(bytes[offset + 3])
                var bit: Bool?
                // bLength(0) type(1) subtype(2) unit(3) source(4) wMaxMultiplier(5,6) bControlSize(7) bmControls(8...)
                if length >= 10, Int(bytes[offset + 7]) >= 2 {
                    bit = (bytes[offset + 9] & 0x04) != 0         // D10 = Power Line Frequency
                }
                return (unitID, currentInterface, bit)
            }
            offset += length
        }
        return nil
    }

    // MARK: Listing

    static func externalCameras() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType]
        if #available(macOS 14.0, *) {
            types = [.external]
        } else {
            types = [.externalUnknown]
        }
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
        return session.devices.filter { $0.modelID.contains("VendorID_") }
    }
}
