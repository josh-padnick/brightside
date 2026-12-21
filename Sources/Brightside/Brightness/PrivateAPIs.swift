import BrightsideCore
import Foundation
import IOKit

/// Looks up a C function at runtime so a missing private symbol degrades to "unsupported"
/// instead of a launch crash.
private func lookup<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as type: T.Type) -> T? {
    guard let handle, let symbol = dlsym(handle, name) else { return nil }
    return unsafeBitCast(symbol, to: type)
}

/// DisplayServices drives the brightness of Apple displays: the built-in panel, Studio Display
/// and Pro Display XDR. It's what the system brightness keys and Control Center use.
enum DisplayServicesAPI {
    private typealias CanChangeBrightness = @convention(c) (UInt32) -> Bool
    private typealias GetBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (UInt32, Float) -> Int32

    nonisolated(unsafe) private static let handle = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let canChange = lookup(handle, "DisplayServicesCanChangeBrightness", as: CanChangeBrightness.self)
    private static let get = lookup(handle, "DisplayServicesGetBrightness", as: GetBrightness.self)
    private static let set = lookup(handle, "DisplayServicesSetBrightness", as: SetBrightness.self)

    static func canChangeBrightness(_ display: DisplayID) -> Bool {
        guard let canChange, get != nil, set != nil else { return false }
        return canChange(display)
    }

    static func brightness(_ display: DisplayID) -> Double? {
        var value: Float = 0
        guard let get, get(display, &value) == 0, value.isFinite else { return nil }
        return Double(value)
    }

    @discardableResult
    static func setBrightness(_ value: Double, for display: DisplayID) -> Bool {
        guard let set else { return false }
        return set(display, Float(value)) == 0
    }
}

/// IOAVService is the Apple Silicon path to a monitor's I2C bus, which carries DDC/CI.
enum IOAVServiceAPI {
    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    nonisolated(unsafe) private static let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
    private static let create = lookup(handle, "IOAVServiceCreateWithService", as: Create.self)
    private static let readI2C = lookup(handle, "IOAVServiceReadI2C", as: Transfer.self)
    private static let writeI2C = lookup(handle, "IOAVServiceWriteI2C", as: Transfer.self)

    /// An external display's DDC channel along with the identity of the display behind it.
    struct ExternalService {
        let identity: DisplayIdentity
        let service: CFTypeRef
    }

    /// Walks the IORegistry in order. Each external `DCPAVServiceProxy` belongs to the
    /// framebuffer that precedes it, whose `ProductAttributes` say which monitor it drives.
    static func externalServices() -> [ExternalService] {
        guard let create, readI2C != nil, writeI2C != nil else { return [] }
        var iterator: io_iterator_t = 0
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard
            IORegistryEntryCreateIterator(root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator)
                == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        var services: [ExternalService] = []
        var framebuffer: DisplayIdentity?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            if let identity = framebufferIdentity(entry) {
                framebuffer = identity
            } else if IOObjectConformsTo(entry, "DCPAVServiceProxy") != 0,
                property(entry, "Location") as? String == "External",
                let identity = framebuffer,
                let service = create(kCFAllocatorDefault, entry)?.takeRetainedValue()
            {
                services.append(ExternalService(identity: identity, service: service))
                framebuffer = nil
            }
        }
        return services
    }

    static func write(_ service: CFTypeRef, _ bytes: [UInt8]) -> Bool {
        guard let writeI2C else { return false }
        var bytes = bytes
        return writeI2C(service, DDC.i2cAddress, DDC.subAddress, &bytes, UInt32(bytes.count)) == kIOReturnSuccess
    }

    static func read(_ service: CFTypeRef, count: Int) -> [UInt8]? {
        guard let readI2C else { return nil }
        var bytes = [UInt8](repeating: 0, count: count)
        guard readI2C(service, DDC.i2cAddress, DDC.subAddress, &bytes, UInt32(count)) == kIOReturnSuccess else { return nil }
        return bytes
    }

    private static func framebufferIdentity(_ entry: io_registry_entry_t) -> DisplayIdentity? {
        guard IOObjectConformsTo(entry, "IOMobileFramebuffer") != 0 || IOObjectConformsTo(entry, "IOMobileFramebufferShim") != 0,
            let attributes = property(entry, "DisplayAttributes") as? [String: Any],
            let product = attributes["ProductAttributes"] as? [String: Any],
            let vendor = product["LegacyManufacturerID"] as? NSNumber,
            let model = product["ProductID"] as? NSNumber
        else { return nil }
        let serial = product["SerialNumber"] as? NSNumber
        return DisplayIdentity(vendor: vendor.uint32Value, model: model.uint32Value, serial: serial?.uint32Value ?? 0)
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
