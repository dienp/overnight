import CoreGraphics
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

public struct Power: Equatable {
    public var onAC = true
    /// nil on Macs without a battery.
    public var percent: Int?
    public var charging = false
    /// Minutes left on battery, when macOS has an estimate.
    public var minutesLeft: Int?

    public init(onAC: Bool = true, percent: Int? = nil) {
        self.onAC = onAC
        self.percent = percent
    }
}

/// The battery's sensors on Apple silicon, through functions IOKit exports but
/// doesn't declare. Looked up by name, so without them there's just no reading.
private enum HeatSensor {
    static func battery() -> Double? {
        func find<T>(_ name: String, _: T.Type) -> T? { dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: T.self) } }
        guard let create = find("IOHIDEventSystemClientCreate", (@convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?).self),
              let match = find("IOHIDEventSystemClientSetMatching", (@convention(c) (AnyObject, CFDictionary) -> Void).self),
              let services = find("IOHIDEventSystemClientCopyServices", (@convention(c) (AnyObject) -> Unmanaged<CFArray>?).self),
              let event = find("IOHIDServiceClientCopyEvent", (@convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?).self),
              let value = find("IOHIDEventGetFloatValue", (@convention(c) (AnyObject, Int32) -> Double).self),
              let client = create(nil)?.takeRetainedValue() else { return nil }
        match(client, ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5, "Product": "gas gauge battery"] as CFDictionary)
        let all = services(client)?.takeRetainedValue() as? [AnyObject] ?? []
        return all.compactMap { event($0, 15, 0, 0).map { value($0.takeRetainedValue(), 15 << 16) } }.filter { (1..<100).contains($0) }.max()
    }
}

/// Readings from macOS, each a call into the kernel's own records.
public enum Mac {
    public static func power() -> Power {
        var p = Power()
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return p }
        p.onAC = (IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?) != kIOPSBatteryPowerValue
        guard let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return p }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            if let now = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 {
                p.percent = min(100, (now * 100 + max / 2) / max)
            }
            p.charging = d[kIOPSIsChargingKey] as? Bool ?? false
            if !p.onAC, let m = d[kIOPSTimeToEmptyKey] as? Int, m > 0 { p.minutesLeft = m }
            break
        }
        return p
    }

    /// The kernel's power manager. The connection is kept: it's one port, and
    /// looking it up again costs more than reading from it.
    public static let rootDomain = IOServiceGetMatchingService(0, IOServiceMatching("IOPMrootDomain"))

    private static func flag(_ key: String) -> Bool? {
        IORegistryEntryCreateCFProperty(rootDomain, key as CFString, nil, 0)?.takeRetainedValue() as? Bool
    }

    /// True while `pmset disablesleep 1` is in effect.
    public static func sleepDisabled() -> Bool { flag("SleepDisabled") ?? false }

    /// nil on Macs without a lid.
    public static func lidClosed() -> Bool? { flag("AppleClamshellState") }

    private static let battery = IOServiceGetMatchingService(0, IOServiceMatching("AppleSmartBattery"))

    /// How hot the Mac is, in °C, measured at the battery: the part that heat
    /// harms, and one that warms slowly, so a busy minute doesn't look like
    /// trouble. The chip is far hotter and guards itself. nil without a battery.
    public static func temperature() -> Double? {
        func read(_ key: String) -> Double? {
            (IORegistryEntryCreateCFProperty(battery, key as CFString, nil, 0)?.takeRetainedValue() as? Int).map(Double.init)
        }
        guard battery != 0 else { return nil }
        // Hundredths of a degree, then tenths of a kelvin. macOS 27 is said to
        // leave these out, and then the sensor itself is asked.
        return [read("VirtualTemperature").map { $0 / 100 }, read("Temperature").map { $0 / 10 - 273.15 }].compactMap { $0 }.first { (1..<100).contains($0) }
            ?? HeatSensor.battery()
    }

    /// Degrees in the unit the user chose. In whole °C first, as the limit is
    /// compared, or in °F a Mac at its limit could read a degree below it.
    public static func degrees(_ celsius: Double, _ locale: Locale = .current) -> String {
        let celsius = celsius.rounded()
        let f = MeasurementFormatter()
        f.locale = locale
        f.numberFormatter.maximumFractionDigits = 0
        return f.string(from: Measurement(value: celsius, unit: UnitTemperature.celsius))
    }

    /// Power and a display of its own plugged in: with its lid shut this Mac is
    /// a desktop, which macOS keeps awake too.
    public static func desk() -> Bool {
        guard power().onAC else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), n: UInt32 = 0
        guard CGGetOnlineDisplayList(8, &ids, &n) == .success else { return false }
        return ids.prefix(Int(n)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    /// Seconds since the last key press or mouse move.
    public static func inputIdle() -> TimeInterval? {
        let hid = IOServiceGetMatchingService(0, IOServiceMatching("IOHIDSystem"))
        guard hid != 0 else { return nil }
        defer { IOObjectRelease(hid) }
        let ns = IORegistryEntryCreateCFProperty(hid, "HIDIdleTime" as CFString, nil, 0)?.takeRetainedValue() as? Int64
        return ns.map { Double($0) / 1e9 }
    }

    /// Someone is using the Mac: the display is on after recent input. A Power
    /// Nap wake, lid shut and screen off, doesn't count.
    public static func userActive() -> Bool {
        var d: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&d) == kIOReturnSuccess, let s = d?.takeRetainedValue() as? [String: Int] else { return false }
        return s["UserIsActive"] ?? 0 > 0
    }

    /// Free and total bytes on the data volume, where everything you write lives.
    public static func disk() -> (free: Int64, total: Int64) {
        var s = statfs()
        guard statfs("/System/Volumes/Data", &s) == 0 || statfs("/", &s) == 0 else { return (0, 0) }
        return (Int64(s.f_bavail) * Int64(s.f_bsize), Int64(s.f_blocks) * Int64(s.f_bsize))
    }

    /// Seconds this Mac has been awake, and awake or asleep. Their difference
    /// grows only while it sleeps.
    public static func clocks() -> (awake: TimeInterval, all: TimeInterval) {
        (Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9, Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9)
    }

    /// A time of day in the user's 12- or 24-hour style.
    public static func clock(_ d: Date) -> String {
        DateFormatter.localizedString(from: d, dateStyle: .none, timeStyle: .short)
    }
}
