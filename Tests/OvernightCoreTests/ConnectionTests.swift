@testable import OvernightCore
import XCTest

final class ConnectionTests: XCTestCase {
    private var home = ""
    private var c: Connections!

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "overnight-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home + "/.claude", withIntermediateDirectories: true)
        for d in [".codex", ".grok", ".cursor"] { mkdir(home + "/" + d, 0o755) }
        try Data("hook".utf8).write(to: URL(fileURLWithPath: home + "/bundled"))
        c = Connections(home: home, bundledHook: home + "/bundled")
        for k in ["CLAUDE_CONFIG_DIR", "CODEX_HOME", "GROK_HOME"] { unsetenv(k) }
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }

    private func put(_ s: String, _ a: Agent) throws { try Data(s.utf8).write(to: URL(fileURLWithPath: c.file(a))) }
    private func get(_ a: Agent) -> String? { FileManager.default.contents(atPath: c.file(a)).map { String(decoding: $0, as: UTF8.self) } }

    /// Each layout comes back byte for byte after connecting and disconnecting.
    func testConnectAndDisconnectLeaveNoTrace() throws {
        let layouts = [
            "{\n  \"b\" : 1,\n  \"hooks\" : {\n    \"Stop\" : [\n      {\n        \"hooks\" : [\n          {\n            \"async\" : true,\n            \"command\" : \"afplay x\"\n          }\n        ]\n      }\n    ]\n  },\n  \"a\" : \"é\\u00e9 \\\" }\"\n}\n",
            "{\"model\":\"opus\",\"z\":[1,2,{\"q\":\"]\"}]}",
            "{\n\t\"model\": \"opus\"\n}\n",
            "{\r\n  \"model\": \"opus\"\r\n}\r\n",
        ]
        for text in layouts {
            try put(text, .claude)
            try c.connect(.claude)
            XCTAssertEqual(c.status(.claude), .on, text)
            let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(get(.claude)!.utf8)) as? [String: Any])
            XCTAssertEqual((o["hooks"] as? [String: Any])?.count, 10)
            // Twice is the same as once.
            let once = get(.claude)
            try c.connect(.claude)
            XCTAssertEqual(get(.claude), once)
            try c.disconnect(.claude)
            XCTAssertEqual(get(.claude)?.filter { !$0.isWhitespace }, text.filter { !$0.isWhitespace })
        }
        // The first one had its own layout, which stays exactly.
        try put(layouts[0], .claude)
        try c.connect(.claude)
        XCTAssertTrue(get(.claude)!.contains("\"async\" : true,\n            \"command\" : \"afplay x\"\n          }\n        ]\n      },\n      {\n        \"hooks\": ["))
        try c.disconnect(.claude)
        XCTAssertEqual(get(.claude), layouts[0])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: c.root), ["hook"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home + "/.claude"), ["settings.json"])
    }

    func testNewFilesAreCreatedAndRemoved() throws {
        for a in Agent.allCases {
            XCTAssertEqual(c.status(a), .off)
            try c.connect(a)
            XCTAssertEqual(c.status(a), a == .codex ? .needsTrust : .on)
            XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(get(a)!.utf8)))
        }
        XCTAssertTrue(get(.window)!.contains("\"version\": 1"))
        c.heard(.codex)
        XCTAssertEqual(c.status(.codex), .on)
        for a in Agent.allCases { try c.disconnect(a) }
        XCTAssertNil(get(.codex))
        XCTAssertNil(get(.grok))
        XCTAssertNil(get(.window))
        XCTAssertNil(get(.claude))
        for d in [".claude", ".codex", ".grok/hooks", ".cursor"] { XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home + "/" + d), []) }
    }

    func testBackupIsFromBeforeTheFirstChange() throws {
        let backup = c.file(.claude) + ".before-overnight", text = "{\"model\":\"opus\",\"hooks\":{}}"
        try put(text, .claude)
        try c.connect(.claude)
        try c.connect(.claude)
        XCTAssertEqual(FileManager.default.contents(atPath: backup), Data(text.utf8))
        unlink(backup)
        try c.connect(.claude, interrupt: false)
        XCTAssertNil(FileManager.default.contents(atPath: backup), "no backup of a file with Overnight's hooks")
        // An empty file someone else made stays.
        for text in ["", "{}"] {
            try? FileManager.default.createDirectory(atPath: home + "/.grok/hooks", withIntermediateDirectories: true)
            try put(text, .grok)
            try c.connect(.grok)
            try c.disconnect(.grok)
            XCTAssertNotNil(get(.grok), text)
        }
        try put("{\"version\":1,\"hooks\":{}}", .window)
        try c.connect(.window)
        try c.disconnect(.window)
        XCTAssertEqual(get(.window)?.filter { !$0.isWhitespace }, "{\"version\":1,\"hooks\":{}}")
    }

    func testLinksAreNeverRemovedOrFollowedIntoNothing() throws {
        let real = home + "/cursor.json", empty = "{\n  \"version\": 1,\n  \"hooks\": {}\n}\n"
        try Data(empty.utf8).write(to: URL(fileURLWithPath: real))
        symlink(real, c.file(.window))
        try c.connect(.window)
        try c.disconnect(.window)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: c.file(.window)), real)
        XCTAssertTrue(FileManager.default.fileExists(atPath: real))
        symlink(home + "/nowhere/settings.json", c.file(.claude))
        XCTAssertThrowsError(try c.connect(.claude))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: c.file(.claude)), home + "/nowhere/settings.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home + "/nowhere"))
    }

    /// Other programs may write "/" as "\/", and may have hooks with a similar name.
    func testFindsItsOwnHookAndNoOther() throws {
        try c.connect(.claude)
        let o = try JSONSerialization.jsonObject(with: Data(get(.claude)!.utf8))
        try JSONSerialization.data(withJSONObject: o, options: .prettyPrinted).write(to: URL(fileURLWithPath: c.file(.claude)))
        XCTAssertTrue(get(.claude)!.contains("\\/.overnight\\/hook"))
        XCTAssertEqual(c.status(.claude), .on)
        try c.disconnect(.claude)
        XCTAssertFalse(get(.claude)?.contains("overnight") ?? false)
        let mine = "{\"hooks\":{\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"/Users/me/.overnight/hooks-of-mine.sh\"}]}]}}"
        try put(mine, .claude)
        XCTAssertEqual(c.status(.claude), .off)
        try c.connect(.claude)
        try c.disconnect(.claude)
        XCTAssertEqual(get(.claude)?.filter { !$0.isWhitespace }, mine)
    }

    func testRefusesOtherEncodings() throws {
        for e in [String.Encoding.utf16, .utf16BigEndian, .utf32LittleEndian] {
            let d = "{\"a\":1}".data(using: e)!
            try d.write(to: URL(fileURLWithPath: c.file(.claude)))
            XCTAssertThrowsError(try c.connect(.claude))
            XCTAssertEqual(FileManager.default.contents(atPath: c.file(.claude)), d)
        }
    }

    func testHookCopyIsNotQuarantined() throws {
        let q = "0181;00000000;Safari;"
        XCTAssertEqual(setxattr(home + "/bundled", "com.apple.quarantine", q, q.utf8.count, 0, 0), 0)
        try c.installHook()
        XCTAssertEqual(getxattr(c.root + "/hook", "com.apple.quarantine", nil, 0, 0, 0), -1)
    }

    func testRefusesWhatItCannotRead() throws {
        for bad in ["{ // comment\n \"a\": 1 }", "[1]", "{\"hooks\": []}", "{\"hooks\": {\"Stop\": 1}}", "{\"a\":", "{\"hooks\":{\"Stop\":[]},\"hooks\":{\"X\":[]}}"] {
            try put(bad, .claude)
            XCTAssertThrowsError(try c.connect(.claude), bad)
            XCTAssertEqual(get(.claude), bad)
        }
    }

    func testKeepsLinksModeAndSharedGroups() throws {
        let real = home + "/dotfiles.json"
        try Data("{}".utf8).write(to: URL(fileURLWithPath: real))
        chmod(real, 0o640)
        symlink(real, c.file(.claude))
        try c.connect(.claude)
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: c.file(.claude)))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: real)[.posixPermissions] as? Int, 0o640)
        // Someone moved their own hook into Overnight's group.
        try put("{\"hooks\":{\"Stop\":[{\"hooks\":[{\"command\":\"mine\"},{\"command\":\"\(c.root)/hook claude\"}]}]}}", .claude)
        try c.disconnect(.claude)
        XCTAssertEqual(get(.claude), "{\"hooks\":{\"Stop\":[{\"hooks\":[{\"command\":\"mine\"}]}]}}")
    }

    func testCommandIsQuotedOnlyWhenNeeded() {
        XCTAssertEqual(Connections(home: "/Users/me", bundledHook: "").command(.codex), "/Users/me/.overnight/hook codex")
        XCTAssertEqual(Connections(home: "/Users/a b", bundledHook: "").command(.grok), "'/Users/a b/.overnight/hook' grok")
    }

    func testInterruptNeedsEveryVersionToKnowIt() {
        XCTAssertTrue(Connections.knowsInterrupt(["2.1.355", "2.1.335"]))
        XCTAssertFalse(Connections.knowsInterrupt(["2.1.355", "2.1.334"]))
        XCTAssertFalse(Connections.knowsInterrupt([]))
    }

    func testAutoContinue() throws {
        let dir = NSTemporaryDirectory() + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: dir) }
        var c = Connections(home: dir, bundledHook: "")
        c.managed = dir + "/org"
        func write(_ path: String, _ text: String) throws {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        XCTAssertEqual(c.autoContinue(), .on, "Claude's default")
        try write(c.file(.claude), #"{"autoContinueAtUsageLimit": false}"#)
        XCTAssertEqual(c.autoContinue(), .off)
        try write(c.managed + "/managed-settings.json", #"{"autoContinueAtUsageLimit": true}"#)
        XCTAssertEqual(c.autoContinue(["2.1.358"]), .on)
        XCTAssertEqual(c.autoContinue(["2.1.358", "2.1.233"]), .tooOld)
        try write(c.managed + "/managed-settings.d/50.json", #"{"autoContinueAtUsageLimit": false}"#)
        XCTAssertEqual(c.autoContinue(), .offByOrganization)
    }
}
