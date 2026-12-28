import Foundation

public enum Mode: String {
    /// Hold only while agents are working. "claude" in the file since before
    /// there were others.
    case agents = "claude"
    case night
}

/// The kinds of notification, each with its own Mac and phone switch.
public enum Alert: String, CaseIterable {
    case asks, done
    case limitHit = "limit_hit"
    case limitMissed = "limit_missed"
    case stopTime = "stop_time"
    /// The battery floor or the heat guard let the Mac sleep.
    case guardTripped = "guard"
    case helper
    /// Something other than Overnight changed the sleep setting.
    case sleepOutside = "sleep_outside"
    case disk

    /// What it's about. A newer notification takes the place of an older one
    /// about the same thing, on the Mac and on the phone.
    public var subject: String {
        switch self {
        case .asks, .done: return "sessions"
        case .limitHit, .limitMissed: return "limit"
        case .stopTime, .guardTripped, .helper, .sleepOutside: return "sleep"
        case .disk: return "disk"
        }
    }

    fileprivate var bit: UInt16 { 1 << UInt16(Alert.allCases.firstIndex(of: self)!) }
}

/// The settings file from 0.1 stays readable both ways: same path, same keys.
public struct Settings: Equatable {
    public var mode = Mode.agents
    public var stopEnabled = true
    /// Minutes after midnight, local time.
    public var stopAt = 8 * 60
    /// How long a run waits for work, and a silent turn counts as working.
    public var idleMinutes = 15
    public var batteryFloor = 10
    public var thermalGuard = true
    /// Hotter than this, in °C at the battery, the Mac may sleep. Batteries
    /// wear out fast above 45.
    public var heatLimit = 45
    /// The limit counts only while the lid is closed. An open Mac gets rid of
    /// its heat, and you're there to notice.
    public var heatLidOnly = true
    /// The alerts switched off, one bit each, for the Mac and the phone.
    private var macOff: UInt16 = 0
    private var phoneOff: UInt16 = 0
    public var storageWarnGB = 30
    public var phoneAlerts = false
    public var ntfyURL = ""
    public var phoneOnlyWhenAway = true
    /// While you use the Mac, a question is a number in the menu bar and not a
    /// notification.
    public var asksInMenuBar = true
    /// Has Keep awake tonight ever worked? Until then the popover explains the
    /// password prompt before it appears.
    public var armedBefore = false
    public var checkUpdates = true
    public var installUpdates = false

    public init() {}

    public func overheats(_ celsius: Double) -> Bool { thermalGuard && celsius.rounded() >= Double(heatLimit) }

    public func onMac(_ a: Alert) -> Bool { macOff & a.bit == 0 }
    public func onPhone(_ a: Alert) -> Bool { phoneOff & a.bit == 0 }
    /// Anywhere at all.
    func wants(_ a: Alert) -> Bool { onMac(a) || phoneAlerts && onPhone(a) }
    public mutating func setMac(_ a: Alert, _ on: Bool) { if on { macOff &= ~a.bit } else { macOff |= a.bit } }
    public mutating func setPhone(_ a: Alert, _ on: Bool) { if on { phoneOff &= ~a.bit } else { phoneOff |= a.bit } }

    public init(json: [String: Any]) {
        func int(_ k: String, _ range: ClosedRange<Int>, _ d: Int) -> Int {
            (json[k] as? Int).map { min(max($0, range.lowerBound), range.upperBound) } ?? d
        }
        func bool(_ k: String, _ d: Bool) -> Bool { json[k] as? Bool ?? d }
        mode = (json["mode"] as? String).flatMap(Mode.init) ?? .agents
        stopEnabled = bool("stop_enabled", true)
        stopAt = (json["stop_at"] as? String).flatMap(Self.minutes) ?? stopAt
        idleMinutes = int("idle_minutes", 1...240, idleMinutes)
        batteryFloor = int("battery_floor", 10...90, batteryFloor) // the helper lets go at 8% by itself
        thermalGuard = bool("thermal_guard", true)
        heatLimit = int("heat_limit", 35...60, heatLimit)
        heatLidOnly = bool("heat_lid_only", true)
        storageWarnGB = int("storage_warn_gb", 1...4000, storageWarnGB)
        phoneAlerts = bool("phone_alerts", false)
        ntfyURL = (json["ntfy_url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        phoneOnlyWhenAway = bool("phone_only_when_away", true)
        asksInMenuBar = bool("asks_in_menu_bar", true)
        armedBefore = bool("armed_before", false)
        checkUpdates = bool("check_updates", true)
        installUpdates = bool("install_updates", false)
        let alerts = json["alerts"] as? [String: Any]
        for a in Alert.allCases {
            guard let c = alerts?[a.rawValue] as? [String: Any] else {
                // The single switch from before there were kinds.
                if a == .done, json["notify_claude_idle"] as? Bool == false {
                    setMac(a, false)
                    setPhone(a, false)
                }
                continue
            }
            setMac(a, c["mac"] as? Bool ?? true)
            setPhone(a, c["phone"] as? Bool ?? true)
        }
    }

    public var json: [String: Any] {
        var alerts: [String: Any] = [:]
        for a in Alert.allCases { alerts[a.rawValue] = ["mac": onMac(a), "phone": onPhone(a)] }
        return [
            "mode": mode.rawValue, "stop_enabled": stopEnabled, "stop_at": Self.text(minutes: stopAt),
            "idle_minutes": idleMinutes, "battery_floor": batteryFloor, "thermal_guard": thermalGuard, "heat_limit": heatLimit,
            "heat_lid_only": heatLidOnly,
            "alerts": alerts, "storage_warn_gb": storageWarnGB,
            "phone_alerts": phoneAlerts, "ntfy_url": ntfyURL, "phone_only_when_away": phoneOnlyWhenAway,
            "asks_in_menu_bar": asksInMenuBar,
            "armed_before": armedBefore, "check_updates": checkUpdates, "install_updates": installUpdates,
        ]
    }

    public static func load(_ path: String) -> Settings {
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Settings() }
        return Settings(json: json)
    }

    public func save(_ path: String) throws {
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        // Holds the phone topic, which works like a password.
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        chmod(path, 0o600)
    }

    /// "08:30" as minutes after midnight.
    static func minutes(_ s: String) -> Int? {
        let p = s.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    static func text(minutes m: Int) -> String {
        let h = m / 60, min = m % 60
        return (h < 10 ? "0" : "") + "\(h):" + (min < 10 ? "0" : "") + "\(min)"
    }

    /// The next time the clock shows the stop time, after `now`.
    public func nextStop(after now: Date) -> Date? {
        guard stopEnabled else { return nil }
        return Calendar.current.nextDate(after: now, matching: DateComponents(hour: stopAt / 60, minute: stopAt % 60, second: 0),
                                         matchingPolicy: .nextTime)
    }
}
