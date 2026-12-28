@testable import OvernightCore
import XCTest

/// Plays whole nights against a Mac made of variables.
final class EngineTests: XCTestCase {
    private var now = t0
    private var asleep: TimeInterval = 0
    private var power = Power(onAC: true, percent: 90)
    private var thermal = ProcessInfo.ThermalState.nominal
    private var heat: Double? = 36
    /// When someone last touched the Mac. Long gone, unless a test says so.
    private var input = Date.distantPast
    private var withdrawn = 0
    private var lid: Bool? = false
    private var user = true
    private var desk = false
    private var hold = false
    private var outside: Bool?
    private var free: Int64 = 500_000_000_000
    private var released = 0
    private var slept = 0
    private var log: [String] = []
    private var words: [String] = []
    private var notes: [(alert: Alert, title: String, body: String)] = []
    private var ticks = 0
    private var e: Engine!

    override func setUp() {
        var w = World()
        w.now = { [unowned self] in now }
        w.clocks = { [unowned self] in (now.timeIntervalSince(t0) - asleep, now.timeIntervalSince(t0)) }
        w.power = { [unowned self] in power }
        w.thermal = { [unowned self] in thermal }
        w.heat = { [unowned self] in heat }
        w.inputIdle = { [unowned self] in now.timeIntervalSince(input) }
        w.withdraw = { [unowned self] in withdrawn += 1 }
        w.lidClosed = { [unowned self] in lid }
        w.desk = { [unowned self] in desk }
        w.sleepDisabled = { [unowned self] in outside ?? hold }
        w.userActive = { [unowned self] in user }
        w.disk = { [unowned self] in (free, 1_000_000_000_000) }
        w.setHold = { [unowned self] in hold = $0 }
        w.release = { [unowned self] in hold = false; released += 1 }
        w.sleep = { [unowned self] in slept += 1 }
        w.log = { [unowned self] kind, text, _ in log.append(kind); words.append(text) }
        // Whatever happens, a notification is short and names no agent.
        w.notify = { [unowned self] in
            XCTAssertLessThanOrEqual($1.count, 32, $1)
            XCTAssertLessThanOrEqual($2.count, 80, $2)
            for name in ["Claude", "Codex", "Grok", "Cursor"] { XCTAssertFalse(($1 + $2).contains(name), "\($1): \($2)") }
            notes.append(($0, $1, $2))
        }
        var s = Settings()
        s.stopEnabled = false
        e = Engine(world: w, settings: s)
        e.connected = true
        e.sessions.evidence.read = { _, _ in nil }
        e.sessions.evidence.modified = { _, _ in nil }
        e.sessions.evidence.cpu = { _ in 0 }
        e.sessions.evidence.startedChild = { _, _, _ in false }
        e.tick()
    }

    /// Lets time pass, ticking only when the engine asked to.
    private func pass(to t: TimeInterval) {
        while e.next <= t0 + t {
            now = e.next
            e.tick()
            ticks += 1
        }
        now = t0 + t
    }

    private func send(_ name: String, _ at: TimeInterval, _ agent: Agent = .claude, session: String = "a", _ change: (inout Message) -> Void = { _ in }) {
        pass(to: at)
        e.sessions.apply(event(name, at, agent, session: session, change))
        e.tick()
    }

    func testAGoodNight() {
        send("UserPromptSubmit", 10)
        e.arm()
        XCTAssertTrue(hold)
        send("UserPromptSubmit", 20, .codex)
        send("Stop", 3000)
        pass(to: 3500)
        XCTAssertTrue(hold, "Codex still works")
        send("Stop", 4000, .codex)
        pass(to: 4100)
        XCTAssertTrue(hold, "a minute longer, in case it goes on")
        pass(to: 4125)
        XCTAssertFalse(hold)
        XCTAssertEqual(notes.map(\.title), ["Work is done"])
        XCTAssertEqual(log, ["claude_active", "arm", "hold_on", "claude_active", "battery", "battery", "claude_idle", "hold_off"])
        XCTAssertTrue(e.armed)
        // It wakes for a scheduled job and works again.
        send("UserPromptSubmit", 9000)
        XCTAssertTrue(hold)
        e.disarm("You stopped it.")
        XCTAssertFalse(hold)
        XCTAssertEqual(released, 1)
    }

    func testAnIdleArmedNightBarelyWakes() {
        e.arm()
        pass(to: 8 * 3600)
        XCTAssertFalse(hold)
        XCTAssertLessThanOrEqual(ticks, 22, "one for the battery log every half hour, and a few after arming")
        setUp()
        ticks = 0
        pass(to: 8 * 3600)
        XCTAssertLessThanOrEqual(ticks, 8, "not armed: once an hour")
    }

    func testQuickRepliesAreNotNews() {
        send("UserPromptSubmit", 10)
        send("Stop", 100)
        pass(to: 1000)
        XCTAssertTrue(notes.isEmpty)
        send("UserPromptSubmit", 1000)
        send("Stop", 1500)
        pass(to: 2000)
        XCTAssertEqual(notes.map(\.body), ["Nothing else is running."])
    }

    func testDoneIsSaidWhileTheMacIsStillAwake() {
        send("UserPromptSubmit", 0)
        e.arm()
        send("Stop", 400)
        pass(to: 800)
        XCTAssertTrue(hold, "the first minutes after arming")
        XCTAssertEqual(notes.map(\.alert), [.done])
        pass(to: 1000)
        XCTAssertFalse(hold)
        XCTAssertEqual(notes.count, 1)
    }

    func testGuardsEndTheRun() {
        e.settings.mode = .night
        e.arm()
        power = Power(onAC: false, percent: 10)
        e.tick()
        XCTAssertTrue(hold)
        power.percent = 9
        e.tick()
        XCTAssertFalse(e.armed || hold)
        power.onAC = true
        e.arm()
        thermal = .serious
        now += 31
        e.tick()
        XCTAssertTrue(e.armed, "busy, but at 36 degrees")
        thermal = .critical
        e.tick()
        XCTAssertTrue(e.armed, "the lid is open")
        lid = true
        e.tick()
        XCTAssertFalse(e.armed)
        thermal = .nominal
        e.settings.stopEnabled = true
        e.settings.stopAt = Calendar.current.component(.hour, from: now + 7200) * 60
        e.arm()
        pass(to: 3 * 3600)
        XCTAssertFalse(e.armed)
        XCTAssertEqual(notes.map(\.alert), [.guardTripped, .guardTripped, .stopTime])
        XCTAssertEqual(released, 3)
    }

    func testStaysAwakeWhenNoAgentReports() {
        e.connected = false
        e.arm()
        pass(to: 5 * 3600)
        XCTAssertTrue(hold)
        XCTAssertTrue(e.status.detail.hasPrefix("No agent is connected"))
    }

    func testALimitLetsTheMacSleepAndSaysSoOnce() {
        send("UserPromptSubmit", 0)
        e.arm()
        let reset = t0 + 7200
        e.sessions.evidence.read = { _, _ in Evidence(limit: LimitHit(resetsAt: reset, message: "m")) }
        send("StopFailure", 1000) { $0.error = "rate_limit" }
        pass(to: 1130)
        XCTAssertFalse(hold)
        XCTAssertEqual(notes.map(\.alert), [.limitHit])
        pass(to: 7200 + 700)
        XCTAssertEqual(notes.map(\.alert), [.limitHit, .limitMissed])
        pass(to: 10 * 3600)
        XCTAssertEqual(notes.count, 2)
        XCTAssertNotNil(e.limit, "still there in the morning")
        pass(to: 15 * 3600)
        XCTAssertNil(e.limit)
    }

    func testEachStopIsSaidOnceAndRightAway() {
        var hits: [String: Evidence] = [:]
        e.sessions.evidence.read = { path, _ in hits[path] }
        func fail(_ id: String, _ at: TimeInterval, _ error: String) {
            send("UserPromptSubmit", at - 5, session: id) { $0.transcript = id }
            if error == "rate_limit" { hits[id] = Evidence(limit: LimitHit(resetsAt: t0 + 7200, message: "m")) }
            send("StopFailure", at, session: id) { $0.error = error; $0.transcript = id }
        }
        fail("a", 10, "server_error")
        fail("b", 100, "rate_limit")
        fail("c", 140, "rate_limit")
        fail("d", 200, "billing_error")
        pass(to: 7000)
        XCTAssertEqual(notes.map(\.alert), [.limitMissed, .limitHit, .limitMissed])
        hits = [:]
        send("Notification", 7210, session: "b") { $0.note = "quota_auto_resume_fired" }
        send("Notification", 7211, session: "c") { $0.note = "quota_auto_resume_fired" }
        pass(to: 7300)
        XCTAssertEqual(notes.count, 3)
    }

    func testAnOldQuestionDoesNotHideDone() {
        send("UserPromptSubmit", 0, session: "q")
        send("PreToolUse", 10, session: "q") { $0.tool = "AskUserQuestion" }
        send("UserPromptSubmit", 4000)
        send("Stop", 8000)
        pass(to: 9000)
        XCTAssertEqual(notes.map(\.alert), [.asks, .done])
        XCTAssertTrue(notes.last!.body.contains("1 needs you."))
    }

    func testSleepNowEndsAtADeskWithTheLidShut() {
        send("UserPromptSubmit", 0)
        e.arm()
        lid = true
        pass(to: 100)
        e.sleepOnce()
        (now, asleep) = (t0 + 3700, 3590)
        e.tick()
        XCTAssertTrue(e.pausing, "a wake nobody sees")
        desk = true
        pass(to: 3760)
        XCTAssertFalse(e.pausing)
        XCTAssertTrue(hold)
    }

    func testClosingALimitedSessionIsNotContinuingIt() {
        for closed in [true, false] {
            setUp()
            log = []
            send("UserPromptSubmit", 0)
            send("UserPromptSubmit", 0) { $0.session = "other"; $0.pid = 101 }
            send("StopFailure", 10) { $0.error = "server_error" }
            send(closed ? "SessionEnd" : "UserPromptSubmit", 100)
            XCTAssertEqual(log.contains("limit_cleared"), !closed)
        }
    }

    func testSleepNowPausesUntilSomeoneIsBack() {
        e.settings.mode = .night
        e.arm()
        pass(to: 100)
        e.sleepOnce()
        XCTAssertEqual(slept, 1)
        XCTAssertFalse(hold)
        // Asleep for an hour, then a wake with the lid shut.
        asleep = 3600
        now += 3600
        lid = true
        user = false
        e.tick()
        XCTAssertFalse(hold)
        lid = false
        user = true
        e.tick()
        XCTAssertTrue(hold)
        // Something keeps it from sleeping.
        e.sleepOnce()
        pass(to: now.timeIntervalSince(t0) + 90)
        XCTAssertTrue(hold)
        XCTAssertNotNil(e.error)
    }

    func testSleepChangedByOthers() {
        outside = true
        e.tick()
        e.tick()
        XCTAssertEqual(notes.map(\.alert), [.sleepOutside])
        XCTAssertEqual(e.status.title, "Sleep is turned off")
        outside = false
        e.arm()
        XCTAssertEqual(notes.count, 1)
        pass(to: 40)
        XCTAssertNil(e.error)
        pass(to: 60)
        XCTAssertEqual(e.error, Engine.mismatch)
        outside = nil
        pass(to: 200)
        XCTAssertNil(e.error)
    }

    func testHelperGoneAndDiskLow() {
        e.helperStopped()
        XCTAssertTrue(notes.isEmpty)
        e.arm()
        e.helperStopped()
        XCTAssertFalse(e.armed)
        free = 5_000_000_000
        pass(to: 4000)
        pass(to: 9000)
        XCTAssertEqual(notes.map(\.alert), [.helper, .disk])
    }

    func testAHelperThatWasKilledLeavesSleepOff() {
        e.arm()
        outside = true
        e.helperStopped()
        pass(to: 4000)
        XCTAssertEqual(notes.map(\.alert), [.helper], "one note, not a second one blaming someone else")
        XCTAssertTrue(e.error?.contains("still turned off") ?? false)
    }

    /// Closing the lid with nothing running mustn't look like an agent that went quiet.
    func testSleepIsNotSilence() {
        e.sessions.evidence.read = { _, _ in Evidence(lastWork: t0 + 5) }
        e.sessions.evidence.modified = { _, _ in t0 + 5 }
        send("UserPromptSubmit", 0)
        asleep = 5 * 3600
        now += 5 * 3600
        e.tick()
        XCTAssertTrue(e.sessions.holding)
        pass(to: now.timeIntervalSince(t0) + 600)
        XCTAssertTrue(e.sessions.holding)
        pass(to: now.timeIntervalSince(t0) + 1200)
        XCTAssertFalse(e.sessions.holding)
    }

    func testAsksNeverNameTheSession() {
        send("UserPromptSubmit", 0) { $0.cwd = "/secret/project" }
        send("PermissionRequest", 10) { $0.cwd = "/secret/project" }
        pass(to: 100)
        XCTAssertEqual(notes.map(\.title), ["A session needs approval"])
        XCTAssertFalse(notes[0].body.contains("project"))
    }

    func testTheHeatLimitIsYours() {
        e.settings.mode = .night
        e.settings.heatLimit = 42
        lid = true
        e.arm()
        XCTAssertEqual(e.next, t0 + 180, "six degrees to go")
        heat = 41.4
        pass(to: 200)
        XCTAssertTrue(hold)
        XCTAssertEqual(e.next.timeIntervalSince(now), 40, accuracy: 0.1, "a minute after the last look")
        heat = 41.6
        pass(to: 300)
        XCTAssertFalse(e.armed || hold)
        XCTAssertEqual(notes.map(\.alert), [.guardTripped])
        XCTAssertEqual(notes[0].title, "Too hot: \(Mac.degrees(42))")
        e.settings.thermalGuard = false
        heat = 70
        e.arm()
        XCTAssertTrue(hold)
        // Without a reading, macOS's word decides.
        e.settings.thermalGuard = true
        heat = nil
        now += 31
        e.tick()
        XCTAssertTrue(hold)
        thermal = .serious
        e.tick()
        XCTAssertFalse(hold)
    }

    func testTheHeatLimitWaitsForTheLid() {
        e.settings.mode = .night
        e.arm()
        XCTAssertEqual(e.next, t0 + 900, "only the wait for work: nothing to watch while the lid is open")
        heat = 47
        pass(to: 3700)
        e.tick()
        XCTAssertTrue(hold)
        XCTAssertTrue(notes.isEmpty)
        XCTAssertTrue(e.status.detail.contains(Mac.degrees(47)), "closing it now would end the run: \(e.status.detail)")
        XCTAssertFalse(e.status.detail.contains("can close"))
        // It cooled down, so closing the lid is fine, and the watch starts.
        heat = 41
        now += 31
        e.tick()
        XCTAssertTrue(e.status.detail.contains("can close"))
        lid = true
        e.tick()
        XCTAssertTrue(hold)
        XCTAssertEqual(e.next.timeIntervalSince(now), 120, accuracy: 0.1)
        // Opened in time, it goes on. Closed while hot, it ends.
        lid = false
        heat = 46
        now += 120
        e.tick()
        XCTAssertTrue(hold)
        lid = true
        e.tick()
        XCTAssertFalse(e.armed || hold)
        XCTAssertEqual(notes.map(\.alert), [.guardTripped])
        XCTAssertTrue(words.last!.contains("with the lid closed"), words.last!)
        // A Mac without a lid has nothing to close.
        lid = nil
        e.arm()
        XCTAssertTrue(hold)
        // Counting always, it doesn't wait for the lid.
        lid = false
        e.settings.heatLidOnly = false
        now += 31
        e.tick()
        XCTAssertFalse(e.armed || hold)
        XCTAssertFalse(words.last!.contains("lid"), words.last!)
        heat = 41
        now += 31
        e.arm()
        XCTAssertEqual(e.next.timeIntervalSince(now), 120, accuracy: 0.1, "watched with the lid open too")
    }

    /// Ten sessions that ask every few minutes, all night.
    func testManySessionsMakeAFewNotifications() {
        e.settings.mode = .night
        e.arm()
        for i in 0..<10 { send("UserPromptSubmit", Double(i), session: "s\(i)") }
        for round in 0..<96 {
            let t = 60 + Double(round) * 300
            send("PermissionRequest", t, session: "s\(round % 10)") { $0.tool = "Bash" }
        }
        XCTAssertEqual(notes.first?.title, "A session needs approval")
        XCTAssertEqual(notes.first?.body, "9 working.")
        XCTAssertLessThanOrEqual(notes.count, 11, "8 hours: at once, after 10 and 30 minutes, then hourly")
        XCTAssertGreaterThanOrEqual(notes.count, 4)
        XCTAssertTrue(notes[1].title.hasSuffix(" sessions need you"), notes[1].title)
    }

    func testQuestionsAreQuietWhileYouAreHere() {
        input = now
        send("UserPromptSubmit", 0)
        send("UserPromptSubmit", 1, .codex, session: "b")
        input = now + 100
        send("PermissionRequest", 100) { $0.tool = "Bash" }
        pass(to: 200)
        XCTAssertTrue(notes.isEmpty)
        XCTAssertEqual(e.waiting(since: t0), 1, "in the menu bar")
        XCTAssertEqual(e.waiting(since: t0 + 150), 0, "you've looked since")
        // You leave without answering it.
        pass(to: 460)
        XCTAssertEqual(notes.map(\.title), ["A session needs approval"])
        // You're back and answer.
        input = now
        send("UserPromptSubmit", 470)
        XCTAssertEqual(withdrawn, 1)
        // The other way round, for those who want it.
        e.settings.asksInMenuBar = false
        input = t0 + 2000
        send("PermissionRequest", 2000) { $0.tool = "Bash" }
        pass(to: 2040)
        XCTAssertEqual(notes.count, 2)
    }

    func testDoneAtTheMacLeavesTheQuestionInTheMenuBar() {
        send("UserPromptSubmit", 0, session: "q")
        send("UserPromptSubmit", 1)
        input = t0 + 500
        send("PreToolUse", 500, session: "q") { $0.tool = "AskUserQuestion" }
        send("Stop", 510)
        pass(to: 700)
        XCTAssertEqual(notes.map(\.alert), [.done])
        pass(to: 900)
        XCTAssertEqual(notes.map(\.alert), [.done], "not yet: ten minutes after the last one")
        pass(to: 1300)
        XCTAssertEqual(notes.map(\.alert), [.done, .asks])
    }

    /// With the lid shut the Mac is asleep a minute after the last work.
    func testTheLastWordComesBeforeTheMacSleeps() {
        lid = true
        for i in 0..<3 { send("UserPromptSubmit", Double(i), session: "s\(i)") }
        e.arm()
        send("PermissionRequest", 1000, session: "s0") { $0.tool = "Bash" }
        pass(to: 1040)
        XCTAssertEqual(notes.count, 1)
        send("PermissionRequest", 1100, session: "s1") { $0.tool = "Bash" }
        send("Stop", 1120, session: "s2")
        while hold { now = e.next; e.tick() }
        XCTAssertLessThan(now, t0 + 1300)
        XCTAssertEqual(notes.count, 2, "before the ten minutes are over")
        XCTAssertEqual(notes[1].title, "2 sessions need you")
        XCTAssertEqual(notes[1].body, "1 done. The Mac can sleep now.")
    }

    func testARunThatEndsEarlySaysWhatItLeaves() {
        send("UserPromptSubmit", 0)
        e.arm()
        power = Power(onAC: false, percent: 5)
        e.tick()
        XCTAssertEqual(notes[0].title, "Battery at 5%")
        XCTAssertEqual(notes[0].body, "The Mac can sleep now. 1 working.")
    }
}
