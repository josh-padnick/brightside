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

    /// Finds each external display's DDC channel and the identity of the monitor behind it.
    ///
    /// On Apple Silicon, display coprocessor N drives framebuffer `dispextN` and owns the DDC
    /// proxy under `dcpextN`. Pairing by that shared index is structural, unlike relying on the
    /// registry's iteration order. A proxy whose framebuffer can't be identified is skipped, so
    /// its monitor falls back to software dimming.
    static func externalServices() -> [ExternalService] {
        guard let create, readI2C != nil, writeI2C != nil else { return [] }

        var identities: [Int: DisplayIdentity] = [:]
        forEachService(matching: "IOMobileFramebufferShim") { framebuffer in
            guard let index = coprocessorIndex(parentOf: framebuffer, prefix: "dispext"),
                let identity = framebufferIdentity(framebuffer)
            else { return }
            identities[index] = identity
        }

        var services: [ExternalService] = []
        forEachService(matching: "DCPAVServiceProxy") { proxy in
            guard property(proxy, "Location") as? String == "External",
                let index = coprocessorIndex(ancestorOf: proxy, prefix: "dcpext"),
                let identity = identities[index],
                let service = create(kCFAllocatorDefault, proxy)?.takeRetainedValue()
            else { return }
            services.append(ExternalService(identity: identity, service: service))
        }
        return services
    }

    private static func forEachService(matching className: String, _ body: (io_registry_entry_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            body(entry)
            IOObjectRelease(entry)
        }
    }

    /// N for a framebuffer whose direct parent is named `<prefix>N`.
    private static func coprocessorIndex(parentOf entry: io_registry_entry_t, prefix: String) -> Int? {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parent) }
        return index(in: name(of: parent), prefix: prefix)
    }

    /// N for the nearest ancestor named `<prefix>N`.
    private static func coprocessorIndex(ancestorOf entry: io_registry_entry_t, prefix: String) -> Int? {
        var current = entry
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }
        for _ in 0..<16 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
            IOObjectRelease(current)
            current = parent
            if let index = index(in: name(of: current), prefix: prefix) {
                return index
            }
        }
        return nil
    }

    private static func name(of entry: io_registry_entry_t) -> String {
        var buffer = [CChar](repeating: 0, count: 128)  // io_name_t
        guard IORegistryEntryGetName(entry, &buffer) == KERN_SUCCESS else { return "" }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// `prefix` followed by digits only, e.g. "dispext0" -> 0. "dispext0:dcpav-service-epic:0"
    /// doesn't count.
    private static func index(in name: String, prefix: String) -> Int? {
        guard name.hasPrefix(prefix) else { return nil }
        let digits = name.dropFirst(prefix.count)
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else { return nil }
        return Int(digits)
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
        guard let attributes = property(entry, "DisplayAttributes") as? [String: Any],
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
