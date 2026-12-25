@testable import OvernightCore
import XCTest

final class InboxTests: XCTestCase {
    private var dir = ""
    override func setUp() {
        dir = NSTemporaryDirectory() + "inbox-" + UUID().uuidString
        try! FileManager.default.createDirectory(atPath: dir + "/s", withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    private func write(_ name: String, _ text: String) {
        try! Data(text.utf8).write(to: URL(fileURLWithPath: dir + "/tmp"))
        rename(dir + "/tmp", dir + "/s/" + name)
    }
    private func names() -> [String] { try! FileManager.default.contentsOfDirectory(atPath: dir + "/s").sorted() }
    private func wait(_ what: String, _ ok: @escaping () -> Bool) {
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in ok() }, object: nil)], timeout: 60)
        XCTAssertTrue(ok(), what)
    }

    func testReadsChangesAndFollowsProcesses() throws {
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        agent.arguments = ["30"]
        try agent.run()
        defer { agent.terminate() }
        let pid = agent.processIdentifier
        write("claude-dead", "agent=claude\npid=99999\nsession=dead\nevent=UserPromptSubmit\nat=1\n")
        write("junk", "junk")
        var got: [Message] = [], gone: [pid_t] = []
        let inbox = Inbox(dir: dir + "/s")
        inbox.received = { got += $0 }
        inbox.exited = { gone.append($0) }
        inbox.start()
        XCTAssertEqual(got.map(\.signal), [.ended])
        XCTAssertEqual(names(), [])
        got = []
        write("claude-a", "agent=claude\npid=\(pid)\nsession=a\nevent=UserPromptSubmit\nat=5\n")
        wait("prompt") { got.count == 1 }
        write("claude-a", "agent=claude\npid=\(pid)\nsession=a\nevent=Stop\nat=6\n")
        wait("stop") { got.count == 2 }
        XCTAssertEqual(got.last?.signal, .stopped(background: false))
        write("claude-b", "agent=claude\npid=\(pid)\nsession=b\nevent=SessionEnd\nat=7\n")
        wait("end") { got.count == 3 && self.names() == ["claude-a"] }
        agent.terminate()
        wait("exit") { gone == [pid] && self.names() == [] }
        XCTAssertEqual(got.count, 3)
        // Disconnecting removes the folder.
        rmdir(dir + "/s")
        wait("stopped") { !inbox.running }
    }

    func testFindsSessionsAlreadyWorking() throws {
        let sessions = dir + "/.claude/sessions"
        try FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true)
        let began = Double(Processes.start(getpid())!) * 1000
        func put(_ pid: pid_t, _ status: String, _ at: Double) {
            try! Data("{\"sessionId\":\"s\(status)\",\"cwd\":\"/a/b.c d\",\"version\":\"2.1.355\",\"status\":\"\(status)\",\"startedAt\":\(at)}".utf8)
                .write(to: URL(fileURLWithPath: "\(sessions)/\(pid).json"))
        }
        put(getpid(), "busy", began)
        put(99999, "busy", began)
        put(getppid(), "busy", 5)
        let r = Running.claude(dir + "/.claude")
        XCTAssertEqual(r.working.map(\.session), ["sbusy"])
        XCTAssertEqual(r.working.first?.transcript, dir + "/.claude/projects/-a-b-c-d/sbusy.jsonl")
        put(getpid(), "idle", began)
        XCTAssertTrue(Running.claude(dir + "/.claude").working.isEmpty)
    }
}
