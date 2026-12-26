@testable import OvernightCore
import XCTest

final class SessionEdgeTests: XCTestCase {
    private var s = Sessions()
    private var main: Evidence?, sub: Evidence?
    private var written: Date?, subs: Date?
    private var child = false
    override func setUp() {
        s.evidence.read = { [unowned self] p, _ in p.contains("/subagents/") ? sub : main }
        s.evidence.modified = { [unowned self] _, _ in written }
        s.evidence.subagents = { [unowned self] _, _ in subs }
        s.evidence.cpu = { _ in 0 }
        s.evidence.startedChild = { [unowned self] _, _, _ in child }
    }
    @discardableResult private func run(to t: TimeInterval, each: (TimeInterval) -> Void = { _ in }) -> Int {
        var asked = 0
        while let n = s.nextCheck, n <= t0 + t { each(n.timeIntervalSince(t0)); asked += s.check(now: n).count }
        return asked
    }
    private func subAsks(_ at: TimeInterval) { s.apply(event("PermissionRequest", at) { $0.tool = "Bash"; $0.sub = "x" }) }
    private let subWaits = Evidence(lastWork: t0 + 9, openCalls: 1, waiting: ["Bash"])

    // main's Stop wipes a background subagent's approval
    func testStopWipesSubagentApproval() {
        s.apply(event("UserPromptSubmit", 0)); sub = subWaits; main = Evidence(lastWork: t0 + 19)
        subAsks(10)
        s.apply(event("Notification", 16) { $0.note = "permission_prompt" })
        s.apply(event("Stop", 20) { $0.background = true })
        XCTAssertEqual(run(to: 7000), 1, "never announced")
        XCTAssertTrue(s.all[0].asks)
    }
    func testAnswerWipesSubagentApproval() {
        s.apply(event("UserPromptSubmit", 0)); sub = subWaits; main = Evidence(lastWork: t0 + 19)
        subAsks(10)
        s.apply(event("PreToolUse", 12) { $0.tool = "AskUserQuestion" })
        s.apply(event("PostToolUse", 20) { $0.tool = "AskUserQuestion" })
        XCTAssertEqual(run(to: 800), 1)
    }
    // Background work always has an end, whatever else happens to the session.
    func testBackgroundWorkNeverHoldsForever() {
        for last in ["Notification", "SessionStart"] {
            s = Sessions(); setUp(); sub = subWaits; main = Evidence(lastWork: t0 + 19)
            s.apply(event("UserPromptSubmit", 0))
            if last == "SessionStart" { subAsks(10) }
            s.apply(event("PostToolUse", 15) { $0.tool = "mcp__ccd_turn__wrap_up"; $0.ask = true })
            s.apply(event("Stop", 20) { $0.background = true })
            run(to: 200)
            s.apply(event(last, 201, pid: last == "SessionStart" ? 101 : 100) { $0.note = "idle_prompt" })
            XCTAssertEqual(s.all[0].activity, .idle, last)
            run(to: 9000)
            XCTAssertFalse(s.holding, last)
        }
    }
    // main goes on while a background subagent asks
    func testMainWorksWhileBackgroundSubagentAsks() {
        s.apply(event("UserPromptSubmit", 0)); sub = subWaits
        main = Evidence(lastWork: t0 + 5, openCalls: 1, running: ["Bash"], began: [call("Bash", 4, 5)])
        subAsks(10)
        run(to: 200)
        XCTAssertTrue(s.holding, "main's own command still runs")
    }
    func testMainWritesWhileBackgroundSubagentAsks() {
        s.apply(event("UserPromptSubmit", 0)); sub = subWaits
        subAsks(10)
        run(to: 200) { self.main = Evidence(lastWork: t0 + $0 - 2, began: [call("Read", $0 - 4, $0 - 3)]); self.written = t0 + $0 - 2 }
        XCTAssertTrue(s.holding, "main writes all along")
    }
    // stale end measured from `since`
    func testEndBeforeAPromptThatFoundItWorking() {
        s.apply(event("UserPromptSubmit", 0))
        main = Evidence(lastWork: t0 + 90, ended: true, endedAt: t0 + 100) // Esc, no Interrupt hook
        s.apply(event("UserPromptSubmit", 110)); written = t0 + 110
        run(to: 420)
        XCTAssertTrue(s.holding, "second turn is thinking")
        main = Evidence(lastWork: t0 + 430); written = t0 + 430
        run(to: 5000) { self.written = t0 + $0; self.main = Evidence(lastWork: t0 + $0) }
        XCTAssertTrue(s.holding, "and never looked at again")
    }
    func testCodexFailureSoonAfterAnApproval() {
        s.apply(event("UserPromptSubmit", 0, .codex)); s.apply(event("PermissionRequest", 10, .codex) { $0.tool = "Bash" })
        main = Evidence(lastWork: t0 + 10, openCalls: 1); run(to: 100)
        main = Evidence(lastWork: t0 + 103, ended: true, endedAt: t0 + 105, limit: LimitHit(resetsAt: t0 + 9000, message: "m")); written = t0 + 105
        _ = s.stir(.codex, "a", wrote: true, soon: false, t0 + 103)
        run(to: 7000)
        XCTAssertFalse(s.holding, "held for 2 h, limit never told")
        XCTAssertEqual(s.all[0].activity, .stopped)
    }
    func testDeniedWithoutInterrupt() {
        s.apply(event("UserPromptSubmit", 0)); s.apply(event("PermissionRequest", 10) { $0.tool = "Bash" })
        main = Evidence(lastWork: t0 + 100, ended: true, endedAt: t0 + 100); written = t0 + 100
        run(to: 500)
        XCTAssertFalse(s.holding)
    }
    // another call of the same tool begins
    func testAnotherCallOfTheSameToolBegins() {
        s.apply(event("UserPromptSubmit", 0)); s.apply(event("PermissionRequest", 10) { $0.tool = "Read" })
        main = Evidence(lastWork: t0 + 13, openCalls: 1, waiting: ["Read"], began: [call("Read", 11, 12)])
        XCTAssertEqual(run(to: 200), 1)
    }
    // a hook's process while the transcript says the call waits
    func testChildWhileTheCallWaits() {
        s.apply(event("UserPromptSubmit", 0)); s.apply(event("PermissionRequest", 10) { $0.tool = "Bash" })
        main = Evidence(lastWork: t0 + 9, openCalls: 1, waiting: ["Bash"], began: [call("Read", 4, 5)]); child = true
        XCTAssertEqual(run(to: 200), 1)
    }
    // allowed within a second
    func testAllowedAtOnce() {
        s.apply(event("UserPromptSubmit", 0)); s.apply(event("PermissionRequest", 10) { $0.tool = "Bash" })
        main = Evidence(lastWork: t0 + 10.3, openCalls: 1, running: ["Bash"], began: [call("Bash", 9, 10.3)])
        XCTAssertEqual(run(to: 200), 0, "false note")
    }
    // approval drops the 2 h of background work
    func testApprovedBackgroundWork() {
        s.apply(event("UserPromptSubmit", 0)); s.apply(event("Stop", 100) { $0.background = true }); main = Evidence(lastWork: t0 + 99)
        sub = subWaits; run(to: 199); subAsks(200); run(to: 235)
        sub = Evidence(lastWork: t0 + 240, openCalls: 1, waiting: ["Bash"]); written = t0 + 240
        sub = Evidence(lastWork: t0 + 240); run(to: 300)
        XCTAssertFalse(s.all[0].asks)
        sub = Evidence(lastWork: t0 + 241, openCalls: 1, waiting: ["Bash"]); written = t0 + 241
        run(to: 3000)
        XCTAssertTrue(s.holding, "silent background command, 2 h promised")
    }
}

final class EngineEdgeTests: XCTestCase {
    private var now = t0
    private var notes: [(Alert, String, String)] = []
    private var e: Engine!
    override func setUp() {
        var w = World()
        w.now = { [unowned self] in now }
        w.clocks = { [unowned self] in (now.timeIntervalSince(t0), now.timeIntervalSince(t0)) }
        w.power = { Power(onAC: true, percent: 90) }; w.thermal = { .nominal }; w.lidClosed = { false }; w.desk = { false }
        w.sleepDisabled = { false }; w.userActive = { true }; w.disk = { (500_000_000_000, 1_000_000_000_000) }
        w.heat = { 36 }; w.inputIdle = { 1e6 }; w.notify = { [unowned self] in notes.append(($0, $1, $2)) }
        e = Engine(world: w, settings: Settings()); e.connected = true
        e.sessions.evidence.read = { _, _ in nil }; e.sessions.evidence.modified = { _, _ in nil }
        e.sessions.evidence.cpu = { _ in 0 }; e.sessions.evidence.startedChild = { _, _, _ in false }
    }
    private func pass(to t: TimeInterval) { while e.next <= t0 + t { now = e.next; e.tick() }; now = t0 + t }
    private func send(_ n: String, _ at: TimeInterval, _ a: Agent, _ id: String, _ c: (inout Message) -> Void = { _ in }) {
        pass(to: at); e.sessions.apply(event(n, at, a, session: id, c)); e.tick()
    }
    func testALoopOfFailingSessions() {
        e.tick()
        for i in 0..<5 {
            let t = Double(i) * 20
            send("UserPromptSubmit", t + 1, .claude, "s\(i)")
            send("StopFailure", t + 5, .claude, "s\(i)") { $0.error = "server_error" }
            send("SessionEnd", t + 6, .claude, "s\(i)")
        }
        XCTAssertEqual(notes.count, 1, "\(notes.map(\.1))")
    }
    func testPausedIsNotNeedingYou() {
        e.tick()
        e.sessions.evidence.read = { p, a in a == .claude ? Evidence(limit: LimitHit(resetsAt: t0 + 9000, message: "m")) : nil }
        send("UserPromptSubmit", 0, .codex, "c"); send("UserPromptSubmit", 1, .claude, "a")
        send("StopFailure", 10, .claude, "a") { $0.error = "rate_limit" }
        send("Stop", 1000, .codex, "c"); pass(to: 1200)
        XCTAssertFalse(notes.last!.2.contains("needs you"), "\(notes)")
    }
}
