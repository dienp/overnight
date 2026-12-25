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
