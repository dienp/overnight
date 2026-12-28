@testable import OvernightCore
import XCTest

final class PartsTests: XCTestCase {
    private var dir = ""
    override func setUp() {
        dir = NSTemporaryDirectory() + "parts-" + UUID().uuidString
        try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    func testTopicAddresses() {
        XCTAssertEqual(Phone.split(" https://ntfy.sh/abc_1-2/ ")?.server, "https://ntfy.sh")
        XCTAssertEqual(Phone.split("http://10.0.0.2:80/x/topic")?.topic, "topic")
        for bad in ["ntfy.sh/a", "https://ntfy.sh", "https://ntfy.sh/a b", "ftp://x/y", "https:///x", "", "https://ntfy.sh/é"] { XCTAssertNil(Phone.split(bad), bad) }
        let t = Phone.newTopic()
        XCTAssertNotNil(Phone.split(t))
        XCTAssertNotEqual(t, Phone.newTopic())
        XCTAssertEqual(Phone.reason("curl: (6) Could not resolve host: x\n"), "Could not resolve host: x")
    }

    func testScanOutput() {
        let out = "10\t/h/.npm\n900\t/h/.cache/uv\ndu: x: Permission denied\n5\t/other\n"
        XCTAssertEqual(Storage.parse(out, home: "/h").map(\.label), ["uv cache", "npm cache"])
        XCTAssertEqual(Storage.parse(out, home: "/h").first?.bytes, 900 * 1024)
    }

    func testIssueCarriesVersionsAndNothingElse() {
        let u = Links.issue(version: "1.0.0", macOS: "Version 26.0 (Build 1)")
        XCTAssertTrue(u.hasSuffix("Overnight%201.0.0%2C%20macOS%20Version%2026.0%20%28Build%201%29%0A"))
        XCTAssertNotNil(URL(string: u))
    }

    func testLogin() throws {
        let l = Login(home: dir, executable: "/Applications/Overnight.app/Contents/MacOS/overnight")
        l.defaultOn(data: dir)
        XCTAssertTrue(l.on)
        try l.set(false)
        l.defaultOn(data: dir)
        XCTAssertFalse(l.on, "switching it off sticks")
        XCTAssertFalse(Login(home: dir, executable: "/Users/me/Downloads/Overnight.app/x").inApplications)
    }

    func testOneInstance() {
        XCTAssertTrue(Instance.claim(dir))
        XCTAssertFalse(Instance.claim(dir, wait: 0.2))
    }

    func testCommands() {
        XCTAssertEqual(Command.quote("a'b c"), "'a'\\''b c'")
        XCTAssertEqual(Helper.escape("a\"b\\"), "a\\\"b\\\\")
        let done = expectation(description: "ran")
        Command.run("/bin/cat", [], input: "héllo") { code, out, _ in
            XCTAssertEqual(code, 0)
            XCTAssertEqual(out, "héllo")
            done.fulfill()
        }
        let missing = expectation(description: "failed")
        Command.run("/nope", []) { code, _, _ in
            XCTAssertNotEqual(code, 0)
            missing.fulfill()
        }
        wait(for: [done, missing], timeout: 60)
    }

    /// The control files and the exit, with an ordinary process as the helper.
    func testHelperFiles() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        let h = Helper(dir: dir, binary: "")
        func has(_ f: String) -> Bool { access(dir + "/" + f, F_OK) == 0 }
        let reapplied = expectation(description: "reapplied"), stopped = expectation(description: "stopped")
        h.reapplied = { reapplied.fulfill() }
        h.stopped = { stopped.fulfill() }
        h.adopt(p.processIdentifier)
        h.hold(true)
        XCTAssertTrue(has("hold"))
        h.hold(false)
        XCTAssertFalse(has("hold"))
        FileManager.default.createFile(atPath: dir + "/reapplied", contents: nil)
        wait(for: [reapplied], timeout: 60)
        XCTAssertFalse(has("reapplied"))
        h.release()
        XCTAssertTrue(has("release"))
        p.terminate()
        wait(for: [stopped], timeout: 60)
        XCTAssertNil(h.pid)
        XCTAssertFalse(has("release"))
    }

    /// Root's processes answer almost nothing to the rest of us. `top` is one
    /// anybody can start.
    func testSeesAHelperThatRunsAsRoot() throws {
        XCTAssertTrue(Helper.runs(1))
        XCTAssertFalse(Helper.runs(99_999_999))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        p.arguments = ["-l", "2", "-s", "1", "-n", "1"]
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let h = Helper(dir: dir, binary: "")
        let stopped = expectation(description: "stopped")
        h.stopped = { stopped.fulfill() }
        h.adopt(p.processIdentifier)
        XCTAssertTrue(Helper.runs(p.processIdentifier))
        wait(for: [stopped], timeout: 60)
        XCTAssertNil(h.pid)
    }

    /// The command root gets, by the same way but as an ordinary user, with a script as the helper.
    func testRootRunsOnlyACheckedCopy() throws {
        let bin = dir + "/it's a helper"
        try Data("#!/bin/sh\necho \"$0 $1 $2\" >\"$1/ran\"\nexec sleep 5\n".utf8).write(to: URL(fileURLWithPath: bin))
        chmod(bin, 0o755)
        let sum = Helper.sha256(bin)
        XCTAssertEqual(sum.count, 64)
        func run(_ sum: String) -> (Int32, String, String) {
            var r: (Int32, String, String) = (-1, "", "")
            let done = expectation(description: "done")
            let line = Helper.command(bin, sum: sum, dir: dir, app: 42, copies: dir + "/copy.")
            Command.run("/usr/bin/osascript", ["-e", "do shell script \"\(Helper.escape(line))\""]) { r = ($0, $1, $2); done.fulfill() }
            wait(for: [done], timeout: 60)
            return r
        }
        let ok = run(sum)
        let pid = try XCTUnwrap(pid_t(ok.1.trimmingCharacters(in: .whitespacesAndNewlines)), ok.2)
        XCTAssertTrue(Helper.runs(pid))
        var ran = ""
        for _ in 0..<600 where !ran.hasSuffix("\n") {
            usleep(100_000)
            ran = (try? String(contentsOfFile: dir + "/ran", encoding: .utf8)) ?? ""
        }
        XCTAssertTrue(ran.hasPrefix(dir + "/copy.") && ran.hasSuffix("/helper \(dir) 42\n"), ran)
        kill(pid, SIGTERM)
        unlink(dir + "/ran")
        let copies = { try FileManager.default.contentsOfDirectory(atPath: self.dir).filter { $0.hasPrefix("copy.") }.count }
        XCTAssertEqual(try copies(), 1)
        // Swapped since the app opened.
        let bad = run(String(repeating: "0", count: 64))
        XCTAssertNotEqual(bad.0, 0)
        XCTAssertTrue(bad.2.contains("helper-changed"), bad.2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/ran"))
        XCTAssertEqual(try copies(), 1, "the refused copy is removed")
    }

    func testLeavesADesktopAwake() {
        let h = Helper(dir: dir, binary: "")
        func has(_ f: String) -> Bool { access(dir + "/" + f, F_OK) == 0 }
        h.desk = { true }
        h.hold(true)
        XCTAssertFalse(has("desk"))
        h.hold(false)
        XCTAssertTrue(has("desk"))
        h.hold(true)
        XCTAssertFalse(has("desk"))
        h.desk = { false }
        h.hold(false)
        XCTAssertFalse(has("desk"))
    }

    func testAMacAtItsLimitReadsLikeIt() {
        for (id, limit) in [("en_US", "108"), ("de_DE", "42")] {
            for t in [41.5, 41.6, 42, 42.4] {
                XCTAssertTrue(Mac.degrees(t, Locale(identifier: id)).hasPrefix(limit), "\(t) in \(id): \(Mac.degrees(t, Locale(identifier: id)))")
            }
        }
    }

    func testReadingsMatchTheCommands() throws {
        let done = expectation(description: "pmset")
        Command.run("/usr/bin/pmset", ["-g"]) { _, out, _ in
            let on = out.split(separator: "\n").contains { $0.contains("SleepDisabled") && $0.hasSuffix("1") }
            XCTAssertEqual(Mac.sleepDisabled(), on)
            done.fulfill()
        }
        let batt = expectation(description: "batt")
        Command.run("/usr/bin/pmset", ["-g", "batt"]) { _, out, _ in
            let p = Mac.power()
            XCTAssertEqual(p.onAC, out.contains("'AC Power'"))
            if let pct = p.percent { XCTAssertTrue(out.contains("\(pct)%"), out) }
            batt.fulfill()
        }
        wait(for: [done, batt], timeout: 60)
        XCTAssertGreaterThan(Mac.disk().total, Mac.disk().free)
        XCTAssertNotNil(Mac.inputIdle())
        // Macs that build this without a battery have none.
        if let t = Mac.temperature() { XCTAssertTrue((5..<70).contains(t), "\(t)") }
        let c = Mac.clocks()
        XCTAssertGreaterThanOrEqual(c.all, c.awake)
    }
}
