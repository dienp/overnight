@testable import OvernightCore
import XCTest

final class SettingsTests: XCTestCase {
    func testOutOfRangeAndMissingValues() {
        let s = Settings(json: ["idle_minutes": 0, "battery_floor": 1, "stop_at": "25:99", "cleanup_prompt": "  ", "mode": "night"])
        XCTAssertEqual(s.idleMinutes, 1)
        XCTAssertEqual(s.batteryFloor, 10)
        XCTAssertEqual(s.stopAt, 480)
        XCTAssertEqual(s.heatLimit, 45)
        XCTAssertEqual(Settings(json: ["heat_limit": 90]).heatLimit, 60)
        XCTAssertEqual(s.cleanupPrompt, Settings.defaultCleanupPrompt)
        XCTAssertEqual(s.mode, .night)
        XCTAssertTrue(s.checkUpdates)
        XCTAssertFalse(s.installUpdates)
    }

    func testAlertsRoundTripAndOldSwitch() {
        var s = Settings(json: ["notify_claude_idle": false])
        XCTAssertFalse(s.onMac(.done) || s.onPhone(.done))
        XCTAssertTrue(s.onMac(.asks))
        s.setPhone(.disk, false)
        s.heatLimit = 50
        s.asksInMenuBar = false
        s.ntfyURL = "https://ntfy.sh/x"
        s.stopAt = 7 * 60 + 5
        XCTAssertEqual(Settings(json: s.json), s)
        XCTAssertEqual(s.json["stop_at"] as? String, "07:05")
    }

    func testNextStop() {
        let c = Calendar.current
        func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { c.date(from: DateComponents(year: 2026, month: 10, day: d, hour: h, minute: m))! }
        var s = Settings()
        XCTAssertEqual(s.nextStop(after: at(29, 23)), at(30, 8))
        XCTAssertEqual(s.nextStop(after: at(29, 7)), at(29, 8))
        XCTAssertEqual(s.nextStop(after: at(29, 8)), at(30, 8))
        s.stopEnabled = false
        XCTAssertNil(s.nextStop(after: at(29, 7)))
    }
}

final class EventLogTests: XCTestCase {
    private func ev(_ h: Double, _ kind: String, _ battery: Int? = nil) -> EventLog.Event {
        .init(at: Date(timeIntervalSince1970: h * 3600), kind: kind, text: kind, battery: battery)
    }

    func testSummarizesTheLastRun() throws {
        let events = [ev(20, "arm", 90), ev(21, "disarm", 80), ev(23, "arm", 100), ev(23, "hold_on"), ev(23, "claude_active"), ev(26, "claude_idle"),
                      ev(26, "hold_off"), ev(31, "battery", 74), ev(32, "guard", 70), ev(33, "lid_opened", 70)]
        let s = try XCTUnwrap(EventLog.summarize(events, now: Date(timeIntervalSince1970: 34 * 3600)))
        XCTAssertEqual(s.held, 3 * 3600)
        XCTAssertEqual(s.worked, 3 * 3600)
        XCTAssertEqual(s.batteryStart, 100)
        XCTAssertEqual(s.batteryEnd, 70)
        XCTAssertEqual(s.endedBy, "guard")
        let open = EventLog.summarize([ev(23, "arm"), ev(23, "hold_on")], now: Date(timeIntervalSince1970: 25.5 * 3600))
        XCTAssertEqual(open?.held, 2.5 * 3600)
        XCTAssertNil(open?.to)
        XCTAssertNil(EventLog.summarize([], now: Date()))
    }

    func testReadsWhatTheOldVersionWroteAndItself() throws {
        let path = NSTemporaryDirectory() + UUID().uuidString
        defer { unlink(path) }
        try Data("{\"ts\":\"2026-10-29T23:00:00.123456+07:00\",\"kind\":\"arm\",\"msg\":\"é\",\"battery\":90}\nbroken\n".utf8).write(to: URL(fileURLWithPath: path))
        let log = EventLog(path: path)
        let now = Date(timeIntervalSince1970: 1_798_200_000.25)
        log.append("power", "Plugged \"in\"/", battery: 50, at: now)
        let e = log.read(since: .distantPast)
        XCTAssertEqual(e.map(\.kind), ["arm", "power"])
        XCTAssertEqual(e[0].at.timeIntervalSince1970, 1_793_289_600.123456, accuracy: 0.001)
        XCTAssertEqual(e[1].at.timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 0.002)
        XCTAssertEqual(e[1].text, "Plugged \"in\"/")
        XCTAssertEqual(log.read(since: now - 1).count, 1)
        XCTAssertEqual(EventLog.date("2026-10-29T16:00:00Z"), EventLog.date("2026-10-29T23:00:00+07:00"))
        XCTAssertNil(EventLog.date("2026-10"))
    }
}
