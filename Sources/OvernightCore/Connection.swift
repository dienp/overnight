import Darwin
import Foundation

/// Connects Overnight to an agent by adding lifecycle hooks to its settings,
/// and takes them out again. Only ever on the user's click.
public struct Connections {
    public enum Status: Equatable {
        /// Nothing of this agent on the Mac.
        case notInstalled
        case off
        case on
        /// Codex runs a new hook only once you've trusted it.
        case needsTrust
    }

    public struct Failure: LocalizedError {
        public var errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    public let home: String
    /// The hook inside the app. The agents run a copy, so moving, updating or
    /// deleting the app never breaks them.
    let bundledHook: String

    public init(home: String, bundledHook: String) {
        self.home = home
        self.bundledHook = bundledHook
    }

    public var root: String { home + "/.overnight" }
    /// One small file per session, written by the hook.
    public var inbox: String { root + "/s" }
    var hook: String { root + "/hook" }

    /// Whether a command is Overnight's: the hook's path, then its end or an argument.
    private static func ours(command s: String) -> Bool {
        guard let r = s.range(of: "/.overnight/hook") else { return false }
        return s[r.upperBound...].first.map { " '\"".contains($0) } ?? true
    }

    /// Where an organization's settings for Claude Code are.
    var managed = "/Library/Application Support/ClaudeCode"
    /// Where Claude Code keeps its settings, sessions and transcripts.
    public var claudeFolder: String { env("CLAUDE_CONFIG_DIR") ?? home + "/.claude" }

    /// The claude command, to ask for its version.
    public var claudeCommand: String? {
        [home + "/.local/bin/claude", home + "/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { access($0, X_OK) == 0 }
    }

    public func file(_ a: Agent) -> String {
        switch a {
        case .claude: return claudeFolder + "/settings.json"
        case .codex: return (env("CODEX_HOME") ?? home + "/.codex") + "/hooks.json"
        // A file of Overnight's own: Grok reads every JSON file in this folder.
        case .grok: return (env("GROK_HOME") ?? home + "/.grok") + "/hooks/overnight.json"
        case .window: return home + "/.cursor/hooks.json"
        }
    }

    private func env(_ k: String) -> String? { ProcessInfo.processInfo.environment[k].flatMap { $0.isEmpty ? nil : $0 } }

    private func exists(_ p: String) -> Bool { access(p, F_OK) == 0 }

    public func installed(_ a: Agent) -> Bool {
        switch a {
        case .claude, .codex: return exists((file(a) as NSString).deletingLastPathComponent)
        case .grok: return exists(home + "/.grok")
        case .window: return exists(home + "/.cursor")
        }
    }

    public func status(_ a: Agent) -> Status {
        guard let data = FileManager.default.contents(atPath: file(a)), Self.connected(data) else { return installed(a) ? .off : .notInstalled }
        return a == .codex && !exists(root + "/codex-ok") ? .needsTrust : .on
    }

    /// Codex's first event is the proof that its hooks are trusted.
    public func heard(_ a: Agent) {
        if a == .codex, !exists(root + "/codex-ok") { close(open(root + "/codex-ok", O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)) }
    }

    /// Whether settings have Overnight's hook in them.
    private static func connected(_ settings: Data) -> Bool {
        let o = try? JSONSerialization.jsonObject(with: settings) as? [String: Any]
        return (o?["hooks"] as? [String: Any])?.values.contains(where: ours) ?? false
    }

    /// Whether a handler, a group of them or an event's list has Overnight's hook.
    private static func ours(_ v: Any?) -> Bool {
        if let a = v as? [Any] { return a.contains(where: ours) }
        guard let o = v as? [String: Any] else { return false }
        return (o["command"] as? String).map(ours(command:)) ?? false || ours(o["hooks"])
    }

    /// The command, quoted when the home folder's name needs it. Codex trusts
    /// this exact text, so it must never change.
    func command(_ a: Agent) -> String {
        let plain = hook.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || "/._-".unicodeScalars.contains($0) }
        return (plain ? hook : Command.quote(hook)) + " " + a.rawValue
    }

    /// The events each agent is asked for, with the tools that matter.
    static func events(_ a: Agent, interrupt: Bool = true) -> [(event: String, tools: String?)] {
        switch a {
        case .claude:
            let answers = "AskUserQuestion|ExitPlanMode"
            return [("SessionStart", nil), ("UserPromptSubmit", nil), ("PermissionRequest", nil), ("PreToolUse", answers),
                    ("PostToolUse", answers + "|mcp__ccd_turn__wrap_up"), ("Notification", nil), ("Stop", nil), ("StopFailure", nil)]
                + (interrupt ? [("Interrupt", nil)] : []) + [("SessionEnd", nil)]
        case .codex:
            let ask = "^request_user_input$"
            return [("SessionStart", nil), ("UserPromptSubmit", nil), ("PermissionRequest", nil), ("PreToolUse", ask),
                    ("PostToolUse", ask), ("Stop", nil), ("Interrupt", nil), ("SessionEnd", nil)]
        case .grok:
            return [("SessionStart", nil), ("UserPromptSubmit", nil), ("Notification", nil), ("Stop", nil), ("StopFailure", nil),
                    ("StopCancelled", nil), ("SessionEnd", nil)]
        case .window:
            return [("sessionStart", nil), ("beforeSubmitPrompt", nil), ("stop", nil), ("sessionEnd", nil)]
        }
    }

    private func entry(_ a: Agent, _ tools: String?) -> String {
        func q(_ s: String) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self) }
        let run = "\"command\": \(q(command(a))),\n"
        if a == .window { return "{\n  \(run)  \"timeout\": 3\n}" }
        return "{\n" + (tools.map { "  \"matcher\": \(q($0)),\n" } ?? "")
            + "  \"hooks\": [\n    {\n      \"type\": \"command\",\n      \(run)      \"timeout\": 3\n    }\n  ]\n}"
    }

    /// Adds the hooks. `interrupt` is false for a Claude Code too old to know
    /// that event, which would warn about it.
    public func connect(_ a: Agent, interrupt: Bool = true) throws {
        try installHook()
        try edit(file(a), create: a == .window ? "{\n  \"version\": 1,\n  \"hooks\": {}\n}\n" : "{\n  \"hooks\": {}\n}\n") { json in
            try Self.strip(&json)
            if json.member("hooks", of: json.root) == nil { json.append("\"hooks\": {}", to: json.root) }
            for (event, tools) in Self.events(a, interrupt: interrupt) {
                guard let hooks = json.member("hooks", of: json.root), json.bytes[hooks.lowerBound] == UInt8(ascii: "{") else { throw JSONText.Broken() }
                if json.member(event, of: hooks) == nil { json.append("\"\(event)\": []", to: hooks) }
                guard let list = json.member("hooks", of: json.root).flatMap({ json.member(event, of: $0) }),
                      json.bytes[list.lowerBound] == UInt8(ascii: "[") else { throw JSONText.Broken() }
                json.append(entry(a, tools), to: list)
            }
        }
        if a == .codex { unlink(root + "/codex-ok") }
    }

    public func disconnect(_ a: Agent) throws {
        let target = (file(a) as NSString).resolvingSymlinksInPath, backup = target + Self.backup
        if exists(target) {
            let kept = FileManager.default.contents(atPath: backup)
            let before = kept.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            try edit(file(a), create: nil) { json in
                try Self.strip(&json)
                guard before?["hooks"] == nil else { return }
                let items = json.items(of: json.root)
                if let h = items.firstIndex(where: { $0.key == "hooks" }), json.items(of: items[h].value).isEmpty { json.remove(h, from: json.root) }
            }
            // A file that wasn't there before connecting, with nothing added since. The
            // backup says it was, and a link is someone's own arrangement.
            if kept == nil, target == file(a) || !isLink(file(a)), let d = FileManager.default.contents(atPath: target),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], o.keys.allSatisfy({ $0 == "version" && a == .window }) { unlink(target) }
            unlink(backup)
        }
        if a == .codex { unlink(root + "/codex-ok") }
        // The hook itself stays: sessions that are running, or settings copied
        // elsewhere, may still call it. Without the inbox it does nothing.
        if !Agent.allCases.contains(where: { status($0) == .on || status($0) == .needsTrust }) {
            for dir in [inbox, root + "/t"] {
                for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] { unlink(dir + "/" + f) }
                rmdir(dir)
            }
        }
    }

    private func isLink(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFLNK
    }

    private static let backup = ".before-overnight"

    /// Takes out Overnight's hooks, and lists that held nothing else. One at a
    /// time from the top: each removal moves everything after it.
    private static func strip(_ json: inout JSONText) throws {
        next: while let hooks = json.member("hooks", of: json.root) {
            for (e, event) in json.items(of: hooks).enumerated() where ours(json.decoded(event.value)) {
                let groups = json.items(of: event.value)
                for (g, group) in groups.enumerated() where ours(json.decoded(group.value)) {
                    let inner = json.member("hooks", of: group.value)
                    let handlers = inner.map(json.items) ?? []
                    // A group can hold someone else's hook too, if the user moved things around.
                    if let inner, handlers.contains(where: { !ours(json.decoded($0.value)) }) {
                        guard let h = handlers.firstIndex(where: { ours(json.decoded($0.value)) }) else { return }
                        json.remove(h, from: inner)
                    } else {
                        json.remove(g, from: event.value)
                        if groups.count == 1, let hooks = json.member("hooks", of: json.root) { json.remove(e, from: hooks) }
                    }
                    continue next
                }
                return
            }
            return
        }
    }

    /// Changes one settings file, or leaves it exactly as it was.
    private func edit(_ path: String, create: String?, _ change: (inout JSONText) throws -> Void) throws {
        let fm = FileManager.default
        // Dotfile setups link this file elsewhere: change the target, keep the link.
        let target = (path as NSString).resolvingSymlinksInPath
        let old = fm.contents(atPath: target)
        if old == nil, isLink(path) { throw Failure("\(path) is a link to a file that isn\u{2019}t there. Create that file or remove the link, then try again.") }
        if old == nil, exists(target) { throw Failure("Overnight can\u{2019}t read \(path).") }
        var json: JSONText
        do {
            json = try JSONText(old.flatMap { $0.allSatisfy { $0 == 0x20 || $0 == 0x0A } ? nil : $0 } ?? Data((create ?? "{}").utf8))
            try change(&json)
            // Never save something the agent couldn't read.
            _ = try JSONText(Data(json.bytes))
            // A file with "hooks" twice, say, where readers differ on which one counts.
            if create != nil, !Self.connected(Data(json.bytes)) { throw JSONText.Broken() }
        } catch {
            throw Failure("\(path) isn\u{2019}t a settings file Overnight can read, so it was left alone. Fix or move it, then try again.")
        }
        let new = Data(json.bytes)
        if new == old { return }
        try fm.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        var mode: mode_t = 0o600
        var st = stat()
        if stat(target, &st) == 0 { mode = st.st_mode & 0o777 }
        // Before the first change only: a backup with Overnight's hooks is no way back.
        if create != nil, let old, !exists(target + Self.backup), !Self.connected(old) {
            fm.createFile(atPath: target + Self.backup, contents: old, attributes: [.posixPermissions: 0o600])
        }
        // The agent may have saved its own change while this ran.
        guard fm.contents(atPath: target) == old else { throw Failure("\(path) just changed. Try again.") }
        try new.write(to: URL(fileURLWithPath: target), options: .atomic)
        chmod(target, mode)
    }

    /// Copies the hook out of the app, if it's not there or an update changed it.
    public func installHook() throws {
        for dir in [root, inbox, root + "/t"] {
            guard mkdir(dir, 0o700) == 0 || errno == EEXIST else { throw Failure("Overnight can\u{2019}t create \(dir).") }
        }
        let fm = FileManager.default
        if fm.contentsEqual(atPath: bundledHook, andPath: hook) { return }
        let new = hook + ".new"
        unlink(new)
        // A clone shares the app's blocks on disk. Renaming keeps a hook that's running whole.
        guard copyfile(bundledHook, new, nil, copyfile_flags_t(COPYFILE_CLONE)) == 0, chmod(new, 0o755) == 0 else {
            throw Failure("Overnight can\u{2019}t install its hook in \(root).")
        }
        // The user already chose to open the app this came with. Left on, macOS
        // would stop the agents from running it.
        removexattr(new, "com.apple.quarantine", 0)
        guard rename(new, hook) == 0 else { throw Failure("Overnight can\u{2019}t install its hook in \(root).") }
    }

    /// Whether every Claude Code on this Mac knows the Interrupt event.
    public static func knowsInterrupt(_ versions: [String]) -> Bool {
        !versions.isEmpty && versions.allSatisfy { isAtLeast($0, [2, 1, 335]) }
    }

    private static func isAtLeast(_ version: String, _ least: [Int]) -> Bool {
        !version.split(separator: ".").prefix(3).map { Int($0.prefix { $0.isNumber }) ?? 0 }.lexicographicallyPrecedes(least)
    }

    /// Whether Claude Code goes on by itself once a usage limit has reset.
    public enum AutoContinue { case on, off, offByOrganization, tooOld }

    /// `versions` are those of the sessions that run now. It's on unless
    /// someone turned it off, and an organization's settings come first.
    public func autoContinue(_ versions: [String] = []) -> AutoContinue {
        func setting(_ path: String) -> Bool? {
            guard let d = FileManager.default.contents(atPath: path) else { return nil }
            return (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["autoContinueAtUsageLimit"] as? Bool
        }
        let more = (try? FileManager.default.contentsOfDirectory(atPath: managed + "/managed-settings.d")) ?? []
        // The last file that has a say wins.
        let organization = more.sorted(by: >).lazy.filter { $0.hasSuffix(".json") }.compactMap { setting(managed + "/managed-settings.d/" + $0) }.first
            ?? setting(managed + "/managed-settings.json")
        if organization == false { return .offByOrganization }
        if organization == nil, setting(file(.claude)) == false { return .off }
        return versions.allSatisfy { Self.isAtLeast($0, [2, 1, 234]) } ? .on : .tooOld
    }
}
