@testable import OvernightCore
import XCTest

let t0 = Date(timeIntervalSince1970: 1_798_200_000)

func event(_ name: String, _ at: TimeInterval, _ agent: Agent = .claude, session: String = "a", pid: pid_t = 100,
           _ change: (inout Message) -> Void = { _ in }) -> Message {
    var m = Message()
    m.agent = agent
    m.session = session
    m.pid = pid
    m.event = name
    m.at = t0 + at
    m.transcript = "/t"
    change(&m)
    return m
}

func call(_ tool: String, _ written: TimeInterval, _ began: TimeInterval) -> Evidence.Call { .init(tool: tool, written: t0 + written, began: t0 + began) }

final class MessageTests: XCTestCase {
    func testReadsWhatTheHookWrites() throws {
        let m = try XCTUnwrap(Message("v=1\nagent=codex\npid=42\nstart=17\nat=1798200000250\nsession=s=1\nevent=Stop\ncwd=/a b/c\nturn=t1\nbackground=1\nnew=thing\n"))
        XCTAssertEqual(m.agent, .codex)
        XCTAssertEqual(m.session, "s=1")
        XCTAssertEqual(m.cwd, "/a b/c")
        XCTAssertEqual(m.at.timeIntervalSince(t0), 0.25, accuracy: 0.001)
        XCTAssertEqual(m.signal, .stopped(background: true))
        XCTAssertNil(Message("agent=other\nsession=1\nevent=Stop"))
        XCTAssertNil(Message(""))
    }

    func testSignals() {
        func signal(_ e: String, _ a: Agent = .claude, _ c: (inout Message) -> Void = { _ in }) -> Signal? { event(e, 0, a, c).signal }
        XCTAssertEqual(signal("PreToolUse") { $0.tool = "AskUserQuestion" }, .question)
        XCTAssertEqual(signal("PermissionRequest") { $0.tool = "ExitPlanMode" }, .question)
        XCTAssertEqual(signal("PermissionRequest") { $0.tool = "Bash" }, .approval)
        XCTAssertEqual(signal("PermissionRequest") { $0.sub = "x" }, .approval)
        XCTAssertNil(signal("Stop") { $0.sub = "x" })
        XCTAssertNil(signal("Notification", .grok) { $0.sub = "x"; $0.note = "permission_prompt" })
        XCTAssertEqual(signal("PostToolUse") { $0.tool = "mcp__ccd_turn__wrap_up"; $0.ask = true }, .closingQuestion)
        XCTAssertNil(signal("PostToolUse") { $0.tool = "mcp__ccd_turn__wrap_up" })
        XCTAssertEqual(signal("StopFailure") { $0.error = "rate_limit" }, .failed(usageLimit: true))
        XCTAssertEqual(signal("stop", .window) { $0.status = "aborted" }, .cancelled)
        XCTAssertEqual(signal("stop", .window) { $0.status = "completed" }, .stopped(background: false))
        XCTAssertEqual(signal("StopCancelled", .grok), .cancelled)
        XCTAssertNil(signal("SomethingNew"))
    }
}

final class SessionTests: XCTestCase {
    private var s = Sessions()
    private var evidence: Evidence?
    private var written: Date?
    private var cpu = 0.0
    private var child = false
    private var subagents: Date?

    override func setUp() {
        s.evidence.read = { [unowned self] _, _ in evidence }
        s.evidence.modified = { [unowned self] _, _ in written }
        s.evidence.subagents = { [unowned self] _, _ in subagents }
        s.evidence.cpu = { [unowned self] _ in cpu }
        s.evidence.startedChild = { [unowned self] _, _, _ in child }
    }

    /// Runs every check due up to `t`, and returns how many sessions asked.
    @discardableResult private func run(to t: TimeInterval, each: (TimeInterval) -> Void = { _ in }) -> Int {
        var asked = 0, steps = 0
        while let n = s.nextCheck, n <= t0 + t {
            steps += 1
            XCTAssertLessThan(steps, 500, "checks don't settle down")
            guard steps < 500 else { break }
            each(n.timeIntervalSince(t0))
            asked += s.check(now: n).count
        }
        return asked
    }

    func testATurnHoldsUntilItHasSettled() {
        s.apply(event("SessionStart", 0))
        XCTAssertFalse(s.holding)
        s.apply(event("UserPromptSubmit", 1))
        XCTAssertTrue(s.holding)
        s.apply(event("Stop", 100))
        run(to: 150)
        XCTAssertTrue(s.holding, "still settling")
        run(to: 161)
        XCTAssertFalse(s.holding)
        run(to: 900)
        XCTAssertNil(s.nextCheck, "an idle session costs nothing")
    }

    func testAStopAnotherHookBlockedIsNotTheEnd() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("Stop", 100))
        evidence = Evidence(lastWork: t0 + 130)
        run(to: 200)
        XCTAssertEqual(s.all[0].activity, .working)
    }

    func testBusyProcessesKeepItGoing() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("Stop", 100))
        run(to: 1000) { self.cpu = $0 * 0.5 }
        XCTAssertTrue(s.holding)
        run(to: 1200) { _ in self.cpu = 900 }
        XCTAssertFalse(s.holding)
        // Never forever.
        s.apply(event("UserPromptSubmit", 2000))
        s.apply(event("Stop", 2100))
        run(to: 2100 + 7300) { self.cpu = $0 }
        XCTAssertFalse(s.holding)
    }

    func testBackgroundWorkHoldsForAWhile() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("Stop", 100) { $0.background = true })
        run(to: 7000)
        XCTAssertTrue(s.holding)
        XCTAssertEqual(s.all[0].activity, .idle)
        run(to: 7400)
        XCTAssertFalse(s.holding)
        // The next Stop without it ends it sooner.
        s.apply(event("UserPromptSubmit", 8000))
        s.apply(event("Stop", 8100) { $0.background = true })
        s.apply(event("Stop", 8200))
        run(to: 8300)
        XCTAssertFalse(s.holding)
    }

    func testAQuestionIsAnnouncedOnceIfNobodyAnswers() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("PreToolUse", 10) { $0.tool = "AskUserQuestion" })
        s.apply(event("Notification", 16) { $0.note = "permission_prompt" })
        XCTAssertEqual(s.all[0].activity, .question)
        XCTAssertFalse(s.holding)
        XCTAssertEqual(run(to: 39), 0)
        XCTAssertEqual(run(to: 5000), 1)
        s.apply(event("PostToolUse", 5001) { $0.tool = "AskUserQuestion" })
        XCTAssertTrue(s.holding)
        s.apply(event("PreToolUse", 6000) { $0.tool = "AskUserQuestion" })
        s.apply(event("PostToolUse", 6010) { $0.tool = "AskUserQuestion" })
        XCTAssertEqual(run(to: 6100), 0)
    }

    func testAnApprovalShowsInWhatTheAgentDoesNext() {
        for proof in 0..<2 {
            setUp()
            s.apply(event("UserPromptSubmit", 0))
            s.apply(event("PermissionRequest", 10))
            evidence = Evidence(lastWork: t0 + 10)
            XCTAssertEqual(run(to: 60), proof == 0 ? 1 : 1)
            XCTAssertFalse(s.holding)
            if proof == 0 { evidence = Evidence(lastWork: t0 + 80) } else { child = true }
            run(to: 200)
            XCTAssertTrue(s.holding)
            s = Sessions()
            child = false
            evidence = nil
        }
    }

    func testAnApprovalShowsSoonAfterTheAgentStirs() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("PermissionRequest", 10) { $0.tool = "Bash" })
        run(to: 3000)
        XCTAssertFalse(s.holding)
        XCTAssertTrue(s.stir(.claude, s.all[0].id, wrote: false, t0 + 3001))
        XCTAssertFalse(s.stir(.claude, s.all[0].id, wrote: false, t0 + 3004), "a look is due already")
        run(to: 3007.5)
        XCTAssertFalse(s.holding, "nothing to show for it yet")
        child = true
        run(to: 3010)
        XCTAssertTrue(s.holding, "the second stir is looked at too")
        XCTAssertFalse(s.stir(.claude, s.all[0].id, wrote: false, t0 + 3020))
    }

    func testWritingIsLookedAtAtOnceIfYouAreThere() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("PermissionRequest", 10) { $0.tool = "Bash" })
        run(to: 3000)
        evidence = Evidence(lastWork: t0 + 3000)
        XCTAssertTrue(s.stir(.claude, s.all[0].id, wrote: true, t0 + 3001))
        run(to: 3002.5)
        XCTAssertTrue(s.holding)
        // Codex writes as the command starts, which proves nothing for 5 seconds.
        evidence = nil
        s.apply(event("PermissionRequest", 3010) { $0.tool = "Bash" })
        run(to: 3500)
        _ = s.stir(.claude, s.all[0].id, wrote: true, t0 + 3501)
        run(to: 3503)
        child = true
        run(to: 3508)
        XCTAssertTrue(s.holding)
        child = false
        // With nobody there, whatever stirs isn't your answer.
        evidence = nil
        s.apply(event("PermissionRequest", 4000) { $0.tool = "Bash" })
        run(to: 6000)
        let next = s.nextCheck!
        _ = s.stir(.claude, s.all[0].id, wrote: true, soon: false, t0 + 6001)
        XCTAssertGreaterThanOrEqual(s.nextCheck!, min(next, t0 + 6061))
    }

    func testASecondApprovalIsWaitedForLikeTheFirst() {
        s.apply(event("UserPromptSubmit", 0, .codex))
        s.apply(event("PermissionRequest", 10, .codex) { $0.tool = "Bash" })
        XCTAssertEqual(run(to: 45), 1)
        // You allow it. The command ends within a second, and the next one needs you too.
        evidence = Evidence(lastWork: t0 + 50)
        s.apply(event("PermissionRequest", 50, .codex) { $0.tool = "Bash" })
        XCTAssertEqual(run(to: 90), 1)
        XCTAssertEqual(s.all[0].activity, .approval)
    }

    func testACommandInASharedProcessProvesNothing() {
        for (id, at) in [("a", 0.0), ("b", 1)] { s.apply(event("UserPromptSubmit", at, .codex, session: id)) }
        s.apply(event("PermissionRequest", 10, .codex, session: "a") { $0.tool = "shell" })
        child = true
        run(to: 100)
        XCTAssertEqual(s.all[0].activity, .approval, "the command may be the other session's")
    }

    func testOtherSubagentsGoOnWhileOneAsks() {
        s.apply(event("UserPromptSubmit", 0))
        subagents = t0 + 9
        s.apply(event("PermissionRequest", 10) { $0.tool = "Bash"; $0.sub = "x" })
        run(to: 1000) { self.subagents = t0 + $0 - 5 }
        XCTAssertTrue(s.holding)
        XCTAssertTrue(s.all[0].asks)
        run(to: 1500)
        XCTAssertFalse(s.holding, "all of them wait or are done")
    }

    /// What goes on next to a call that waits doesn't mean you allowed it.
    func testAnApprovalOutlastsWorkNextToIt() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("PermissionRequest", 10) { $0.tool = "Bash" })
        evidence = Evidence(lastWork: t0 + 20, openCalls: 2, waiting: ["Bash"], running: ["Read"], began: [call("Read", 9, 20)])
        child = true
        XCTAssertEqual(run(to: 200), 1)
        XCTAssertEqual(s.all[0].activity, .approval)
        XCTAssertTrue(s.holding, "the other call still runs")
        evidence = Evidence(lastWork: t0 + 220, openCalls: 2, running: ["Read", "Bash"], began: [call("Read", 9, 20), call("Bash", 9, 220)])
        run(to: 400)
        XCTAssertEqual(s.all[0].activity, .working)
    }

    func testASubagentsApprovalShowsInItsOwnTranscript() {
        var its = Evidence(lastWork: t0 + 9, openCalls: 1, waiting: ["Bash"])
        s.evidence.read = { path, _ in path == "/p/s/subagents/agent-x.jsonl" ? its : Evidence(lastWork: t0 + 90, openCalls: 2) }
        s.apply(event("UserPromptSubmit", 0) { $0.transcript = "/p/s.jsonl" })
        s.apply(event("PermissionRequest", 10) { $0.transcript = "/p/s.jsonl"; $0.tool = "Bash"; $0.sub = "x" })
        child = true
        XCTAssertEqual(run(to: 200), 1)
        XCTAssertEqual(s.all[0].activity, .approval, "the main session's work, and maybe its command")
        its = Evidence(lastWork: t0 + 210)
        run(to: 400)
        XCTAssertEqual(s.all[0].activity, .working)
    }

    func testAnAmbiguousCommandHoldsForAWhileOnly() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("PermissionRequest", 10) { $0.tool = "Bash" })
        evidence = Evidence(lastWork: t0 + 5, openCalls: 2, waiting: ["Bash"], running: ["Read"], began: [call("Read", 4, 5)])
        run(to: 7000)
        XCTAssertTrue(s.holding)
        run(to: 9000)
        XCTAssertFalse(s.holding)
    }

    /// The transcript still ends with what stopped the turn before.
    func testAnEarlierEndIsNotThisTurns() {
        evidence = Evidence(ended: true, endedAt: t0 - 60, limit: LimitHit(resetsAt: t0 - 30, message: ""))
        s.apply(event("UserPromptSubmit", 0))
        run(to: 800)
        XCTAssertEqual(s.all[0].activity, .working)
        evidence?.endedAt = t0 + 100
        run(to: 1300)
        XCTAssertNotEqual(s.all[0].activity, .working)
    }

    func testStoppingTwiceIsStillStopping() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("Stop", 100))
        run(to: 129)
        evidence = Evidence(lastWork: t0 + 129)
        s.apply(event("Stop", 130))
        run(to: 5000)
        XCTAssertEqual(s.all[0].activity, .idle)
    }

    /// A hook can send Claude back to work minutes after its Stop.
    func testGoingOnLongAfterTheEndIsNoticed() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("Stop", 100))
        run(to: 300)
        XCTAssertFalse(s.holding)
        evidence = Evidence(lastWork: t0 + 310)
        run(to: 500)
        XCTAssertTrue(s.holding)
    }

    func testCodexThinkingWithoutAWordIsWork() {
        s.apply(event("UserPromptSubmit", 0, .codex))
        evidence = Evidence(lastWork: t0 + 5)
        written = t0 + 5
        run(to: 7000)
        XCTAssertTrue(s.holding, "no end on record")
        run(to: 8000)
        XCTAssertFalse(s.holding)
    }

    func testCursorAgentErrorsStop() {
        s.apply(event("beforeSubmitPrompt", 0, .window))
        s.apply(event("stop", 50, .window) { $0.status = "error" })
        XCTAssertEqual(s.all[0].activity, .stopped)
        s.remove(.window)
        XCTAssertTrue(s.all.isEmpty)
    }

    func testAnEarlyLookDoesNotDelayTheNote() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("PermissionRequest", 10) { $0.tool = "Bash" })
        XCTAssertTrue(s.stir(.claude, s.all[0].id, wrote: false, t0 + 12))
        XCTAssertEqual(run(to: 41), 1)
    }

    func testAClosingQuestionWaitsAfterTheTurn() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("PostToolUse", 50) { $0.tool = "mcp__ccd_turn__wrap_up"; $0.ask = true })
        XCTAssertTrue(s.holding)
        s.apply(event("Stop", 60))
        XCTAssertEqual(s.all[0].activity, .question)
        child = true // a server it left running isn't an answer
        XCTAssertEqual(run(to: 3000), 1)
        XCTAssertEqual(s.all[0].activity, .question)
        XCTAssertFalse(s.holding)
        s.apply(event("UserPromptSubmit", 3001))
        XCTAssertEqual(s.all[0].activity, .working)
    }

    func testAnEarlierTurnsEndIsIgnored() {
        s.apply(event("UserPromptSubmit", 0, .grok) { $0.turn = "1" })
        s.apply(event("UserPromptSubmit", 10, .grok) { $0.turn = "2" })
        s.apply(event("StopCancelled", 11, .grok) { $0.turn = "1" })
        XCTAssertEqual(s.all[0].activity, .working)
        s.apply(event("StopCancelled", 12, .grok))
        XCTAssertEqual(s.all[0].activity, .idle)
    }

    func testCompactingDoesNotEndTheTurn() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("SessionStart", 10) { $0.source = "compact" })
        XCTAssertTrue(s.holding)
        s.apply(event("SessionStart", 20, pid: 200) { $0.source = "resume" })
        XCTAssertFalse(s.holding)
    }

    func testASilentTurnCountsAsLongAsSomethingShowsWork() {
        // Writing all along.
        s.apply(event("UserPromptSubmit", 0))
        run(to: 4 * 3600) { self.written = t0 + $0 - 30 }
        XCTAssertTrue(s.holding)
        // A long command: nothing written, but the call is open.
        let last = written!.timeIntervalSince(t0)
        evidence = Evidence(openCalls: 1)
        run(to: last + 7000)
        XCTAssertTrue(s.holding)
        run(to: last + 7900)
        XCTAssertFalse(s.holding)
    }

    func testAnAbandonedTurnEndsAfterTheIdleTime() {
        s.apply(event("UserPromptSubmit", 0))
        written = t0 + 60
        evidence = Evidence(lastWork: t0 + 60)
        run(to: 850)
        XCTAssertTrue(s.holding)
        run(to: 1300)
        XCTAssertFalse(s.holding)
        s.apply(event("UserPromptSubmit", 2000))
        written = t0 + 2010
        evidence = Evidence(ended: true)
        run(to: 2400)
        XCTAssertFalse(s.holding, "interrupted, with no event for it")
    }

    func testALimitWaitsForItsResetAndThenAsksForYou() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("StopFailure", 100) { $0.error = "rate_limit" })
        evidence = Evidence(lastWork: t0 + 99, ended: true, limit: LimitHit(resetsAt: t0 + 3600, message: "m"))
        run(to: 3000)
        XCTAssertEqual(s.all[0].activity, .paused)
        XCTAssertEqual(s.all[0].limit?.resetsAt, t0 + 3600)
        XCTAssertFalse(s.holding)
        run(to: 3600 + 700)
        XCTAssertEqual(s.all[0].activity, .stopped)
        run(to: 11 * 3600)
        XCTAssertEqual(s.all[0].activity, .stopped)
        run(to: 13 * 3600 + 10)
        XCTAssertEqual(s.all[0].activity, .idle)
    }

    func testALimitThatResumesIsWorkAgain() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("StopFailure", 100) { $0.error = "rate_limit" })
        evidence = Evidence(limit: LimitHit(resetsAt: t0 + 3600, message: "m"))
        run(to: 3000)
        evidence = Evidence(lastWork: t0 + 3620)
        run(to: 3700)
        XCTAssertEqual(s.all[0].activity, .working)
        // Waiting inside the turn sends no event at all.
        evidence = Evidence(limit: LimitHit(resetsAt: t0 + 9000, message: "m"))
        run(to: 4400)
        XCTAssertEqual(s.all[0].activity, .paused)
        s.apply(event("Notification", 9001) { $0.note = "quota_auto_resume_fired" })
        XCTAssertEqual(s.all[0].activity, .working)
    }

    func testOtherAgentsAndErrorsStopForGood() {
        s.apply(event("UserPromptSubmit", 0, .grok))
        s.apply(event("StopFailure", 100, .grok) { $0.error = "rate_limit" })
        run(to: 110)
        XCTAssertEqual(s.all[0].activity, .stopped)
        s.apply(event("UserPromptSubmit", 0, session: "b"))
        s.apply(event("StopFailure", 100, session: "b") { $0.error = "server_error" })
        XCTAssertEqual(s.all[1].activity, .stopped)
        XCTAssertEqual(s.all[1].limit?.message, "It stopped on an error (server error).")
    }

    func testCodexTurnThatFailedWithoutAHook() {
        s.apply(event("UserPromptSubmit", 0, .codex) { $0.transcript = "t" })
        evidence = Evidence(ended: true, failure: "It stopped on an error.")
        run(to: 2 * 60)
        XCTAssertEqual(s.all[0].activity, .stopped)
        XCTAssertFalse(s.holding)
        s.apply(event("UserPromptSubmit", 200, .codex) { $0.transcript = "t" })
        evidence = Evidence(ended: true, limit: LimitHit(resetsAt: t0 + 4000, message: "Codex hit a usage limit."))
        run(to: 330)
        XCTAssertEqual(s.all[0].activity, .stopped)
        XCTAssertEqual(s.all[0].limit?.resetsAt, t0 + 4000)
    }

    func testProcessesAndSessionsGo() {
        s.apply(event("UserPromptSubmit", 0))
        s.apply(event("UserPromptSubmit", 0, .codex, pid: 7))
        s.remove(pid: 100)
        XCTAssertEqual(s.all.map(\.agent), [.codex])
        s.apply(event("SessionEnd", 5, .codex, pid: 7))
        XCTAssertTrue(s.all.isEmpty)
        s.adopt(event("busy", 6))
        XCTAssertTrue(s.holding)
    }
}

final class TranscriptTests: XCTestCase {
    private func claude(_ l: String...) -> Evidence { Evidence.claude(Data(l.joined(separator: "\n").utf8)) }
    private let call = #"{"type":"assistant","timestamp":"2026-12-25T08:00:00.000Z","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash"}]}}"#
    private let result = #"{"type":"user","timestamp":"2026-12-25T08:05:00.000Z","message":{"content":[{"type":"tool_result","tool_use_id":"t1"}]}}"#
    private let limit = #"{"type":"assistant","timestamp":"2026-12-25T08:00:00.000Z","isApiErrorMessage":true,"error":"rate_limit","quotaLimits":{"resetsAt":1798200000},"message":{"content":[{"type":"text","text":"You've hit your limit"}]}}"#

    func testClaudeCallsAndEnds() {
        XCTAssertEqual(claude(call).openCalls, 1)
        let done = claude(call, result, #"{"type":"custom-title","customTitle":"x"}"#)
        XCTAssertEqual(done.openCalls, 0)
        XCTAssertEqual(done.lastWork, EventLog.date("2026-12-25T08:05:00Z"))
        XCTAssertTrue(claude(call, #"{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#).ended)
        XCTAssertNil(claude(#"{"type":"user","timestamp":"2026-12-25T09:00:00Z","message":{"content":"<local-command-stdout>"}}"#).lastWork)
        XCTAssertEqual(claude(#"{"isSidechain":true,"# + call.dropFirst()).openCalls, 0)
    }

    func testClaudeSaysWhichCallsBegan() {
        func at(_ s: Int) -> String { "\"timestamp\":\"2026-12-25T10:00:0\(s).000Z\"" }
        let calls = #"{"type":"assistant",\#(at(1)),"message":{"content":[{"type":"tool_use","id":"1","name":"Read"},{"type":"tool_use","id":"2","name":"Bash"}]}}"#
        let e = Evidence.claude(Data((calls + "\n" + #"{"type":"call-started",\#(at(2)),"toolUseId":"1","name":"Read"}"#).utf8))
        XCTAssertEqual(e.openCalls, 2)
        XCTAssertEqual(e.waiting, ["Bash"])
        XCTAssertEqual(e.running, ["Read"])
        XCTAssertEqual(e.began, [Evidence.Call(tool: "Read", written: EventLog.date("2026-12-25T10:00:01.000Z")!, began: EventLog.date("2026-12-25T10:00:02.000Z")!)])
        let side = Data(calls.replacingOccurrences(of: "{\"type\":\"assistant\"", with: "{\"isSidechain\":true,\"type\":\"assistant\"").utf8)
        XCTAssertEqual(Evidence.claude(side).openCalls, 0)
        XCTAssertEqual(Evidence.claude(side, subagent: true).openCalls, 2)
    }

    func testClaudeLimits() {
        XCTAssertEqual(claude(limit).limit, LimitHit(resetsAt: t0, message: "You've hit your limit"))
        XCTAssertNil(claude(limit, call).limit)
        XCTAssertEqual(claude(#"{"type":"system","subtype":"api_error","error":{"rateLimits":{"resetsAt":1798200000}}}"#).limit?.resetsAt, t0)
    }

    func testResetTimesInText() {
        let c = Calendar.current
        func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { c.date(from: DateComponents(year: 2026, month: 10, day: d, hour: h, minute: m))! }
        XCTAssertEqual(Evidence.resetTime("limit · resets 1:40pm (Asia)", after: at(1, 9)), at(1, 13, 40))
        XCTAssertEqual(Evidence.resetTime("resets 12am", after: at(1, 9)), at(2, 0))
        XCTAssertNil(Evidence.resetTime("resets soon", after: at(1, 9)))
        XCTAssertNil(Evidence.resetTime("resets 13pm", after: at(1, 9)))
    }

    func testCodex() {
        func l(_ type: String, _ payload: String) -> String { "{\"timestamp\":\"2026-12-25T08:00:00.000Z\",\"type\":\"\(type)\",\"payload\":{\(payload)}}" }
        func read(_ s: String...) -> Evidence { Evidence.codex(Data(s.joined(separator: "\n").utf8)) }
        let start = l("event_msg", #""type":"task_started""#), call = l("response_item", #""type":"function_call","call_id":"c""#)
        XCTAssertEqual(read(start, call).openCalls, 1)
        XCTAssertEqual(read(start, call, l("response_item", #""type":"function_call_output","call_id":"c""#)).openCalls, 0)
        XCTAssertTrue(read(start, call, l("event_msg", #""type":"turn_aborted""#)).ended)
        XCTAssertFalse(read(l("event_msg", #""type":"task_complete""#), start).ended)
    }

    /// As Codex 0.180 records it. No hook runs for these.
    func testCodexFailures() {
        func read(_ error: String) -> Evidence {
            Evidence.codex(Data("{\"timestamp\":\"2026-12-25T09:02:28.989Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"last_agent_message\":null,\"error\":\(error)}}".utf8))
        }
        let limit = read(#"{"message":"You’ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/settings/usage to purchase more credits or try again at 5:02 PM.","codex_error_info":"usage_limit_exceeded"}"#)
        let c = Calendar.current.dateComponents([.hour, .minute], from: limit.limit?.resetsAt ?? .distantPast)
        XCTAssertEqual([c.hour, c.minute], [17, 2])
        XCTAssertEqual(read(#"{"message":"x","codex_error_info":"server_overloaded"}"#).failure, "It stopped on an error (server overloaded).")
        XCTAssertEqual(read(#"{"message":"x","codex_error_info":{"other":1}}"#).failure, "It stopped on an error.")
        XCTAssertNil(read("null").failure)
        let day = Evidence.codexReset("or try again at Jan 3rd, 2027 5:02 PM.", after: t0)
        XCTAssertEqual(day, Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 3, hour: 17, minute: 2)))
        XCTAssertNil(Evidence.codexReset("try again later", after: t0))
    }
}

final class ProcessTests: XCTestCase {
    func testSeesItsOwnTree() throws {
        let before = Date()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 90 & while :; do :; done"]
        try p.run()
        defer { p.terminate() }
        // A busy build machine can take its time to start it.
        try wait { Processes.tree(p.processIdentifier).count == 2 }
        XCTAssertTrue(Processes.alive(p.processIdentifier, started: 0))
        XCTAssertTrue(Processes.alive(p.processIdentifier, started: Processes.start(p.processIdentifier)!))
        XCTAssertFalse(Processes.alive(p.processIdentifier, started: 5))
        XCTAssertEqual(Processes.tree(p.processIdentifier).count, 2)
        XCTAssertTrue(Processes.startedChild(of: getpid(), after: before - 2))
        XCTAssertFalse(Processes.startedChild(of: getpid(), after: before + 5))
        XCTAssertFalse(Processes.startedChild(of: getpid(), after: before - 2, atLeast: 5))
        XCTAssertFalse(Processes.startedChild(of: 0, after: before - 2))
        XCTAssertNil(Processes.start(99999))
        // As much CPU as ps says, give or take its hundredths.
        try wait { Processes.cpu(p.processIdentifier) > 0.3 }
        let least = try cpuTime(p.processIdentifier), ours = Processes.cpu(p.processIdentifier), most = try cpuTime(p.processIdentifier)
        XCTAssertGreaterThan(least, 0.2)
        XCTAssertGreaterThan(ours, least - 0.03)
        XCTAssertLessThan(ours, most + 0.03)
        kill(Processes.tree(p.processIdentifier).last!, SIGTERM)
    }

    private func wait(_ until: () -> Bool) throws {
        let end = Date() + 60
        while !until() {
            guard Date() < end else { return XCTFail("nothing after a minute") }
            usleep(50_000)
        }
    }

    /// "0:01.25" from ps, in seconds.
    private func cpuTime(_ pid: pid_t) throws -> Double {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-o", "time=", "-p", "\(pid)"]
        p.environment = ["LC_ALL": "C"]
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return try text.split(separator: ":").reduce(0) { try $0 * 60 + XCTUnwrap(Double($1)) }
    }
}
