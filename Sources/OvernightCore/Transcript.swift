import Foundation

public struct LimitHit: Equatable {
    /// nil when the agent didn't say.
    public var resetsAt: Date?
    public var message: String

    static let reached = "Usage limit reached."
    /// "server_error" as "Error: server error."
    static func error(_ kind: String?) -> String { kind.map { "Error: \($0.replacingOccurrences(of: "_", with: " "))." } ?? "It stopped on an error." }
}

/// What the end of a transcript says about its session. The hooks say when a
/// turn starts and ends; this is only read to check on one that went quiet, or
/// that kept going after it said it was done.
public struct Evidence: Equatable {
    /// The last thing the agent itself did.
    public var lastWork: Date?
    /// Tool calls without a result yet.
    public var openCalls = 0
    /// The tools of those that haven't begun: they wait for you, or for their turn.
    public var waiting: [String] = []
    /// The tools of those that have.
    public var running: [String] = []
    /// The calls that began. Empty for a version that doesn't record it.
    public var began: [Call] = []
    public struct Call: Equatable {
        var tool: String
        var written: Date
        var began: Date
    }
    /// The turn was interrupted or completed, and nothing came after.
    public var ended = false
    /// When, or when it hit the limit.
    public var endedAt: Date?
    /// The usage limit it stopped on, unless it went on after it.
    public var limit: LimitHit?
    /// The error that ended the turn, for an agent whose hooks don't say.
    public var failure: String?

    public static func read(_ path: String, agent: Agent) -> Evidence? {
        switch agent {
        case .claude: return tail(path) { claude($0, subagent: path.contains("/subagents/")) }
        case .codex: return tail(path, codex)
        // Their formats aren't documented; the file's own time still says when they last wrote.
        case .grok, .window: return nil
        }
    }

    /// One huge tool result can fill the usual tail, and hide what came before it.
    private static func tail(_ path: String, _ parse: (Data) -> Evidence) -> Evidence? {
        guard let e = Tail.read(path).map(parse) else { return nil }
        return e.lastWork == nil && e.limit == nil && !e.ended ? Tail.read(path, bytes: 4 * 1024 * 1024).map(parse) : e
    }

    public static func written(_ path: String, _ agent: Agent) -> Date? {
        let own = Tail.modified(path)
        guard agent == .claude, let subs = subagents(path) else { return own }
        return max(own ?? subs, subs)
    }

    /// Claude's subagents write to files of their own, next to the session's:
    /// "<session>.jsonl" and "<session>/subagents/*.jsonl".
    public static func subagents(_ path: String, except asker: String? = nil) -> Date? {
        guard path.hasSuffix(".jsonl") else { return nil }
        let dir = path.dropLast(6) + "/subagents"
        return (try? FileManager.default.contentsOfDirectory(atPath: String(dir)))?.lazy
            .filter { $0.hasSuffix(".jsonl") }.map { "\(dir)/\($0)" }.filter { $0 != asker }.compactMap(Tail.modified).max()
    }

    static func subagent(_ id: String, of path: String) -> String { path.dropLast(6) + "/subagents/agent-\(id).jsonl" }

    static func claude(_ tail: Data, subagent: Bool = false) -> Evidence {
        var e = Evidence()
        var open: [String: (tool: String, at: Date)] = [:], begun: Set<String> = []
        for line in tail.split(separator: UInt8(ascii: "\n")) {
            // The desktop app adds bookkeeping lines at any time; only these three say something.
            let user = line.has("\"type\":\"user\""), assistant = line.has("\"type\":\"assistant\"")
            let retrying = !user && !assistant && line.has("\"subtype\":\"api_error\"") && line.has("\"resetsAt\"")
            // Written when a call begins, which is after you allowed it.
            let began = !user && !assistant && line.has("\"type\":\"call-started\"")
            guard user || assistant || retrying || began,
                  let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  subagent || o["isSidechain"] as? Bool != true else { continue }
            let at = (o["timestamp"] as? String).flatMap(EventLog.date)
            if began {
                e.lastWork = at ?? e.lastWork
                if let at, let id = o["toolUseId"] as? String {
                    begun.insert(id)
                    if let call = open[id] { e.began.append(Call(tool: call.tool, written: call.at, began: at)) }
                }
                continue
            }
            if retrying {
                // Waiting out the limit inside the turn (CLAUDE_CODE_RETRY_WATCHDOG).
                let limits = (o["error"] as? [String: Any])?["rateLimits"] as? [String: Any]
                if let r = limits?["resetsAt"] as? Double {
                    e.endedAt = at
                    e.limit = LimitHit(resetsAt: Date(timeIntervalSince1970: r), message: "Waiting for the usage limit to reset, then retrying.")
                }
                continue
            }
            let content = (o["message"] as? [String: Any])?["content"]
            let blocks = content as? [[String: Any]] ?? []
            if o["isApiErrorMessage"] as? Bool == true {
                guard o["error"] as? String == "rate_limit" else { continue }
                let text = blocks.first?["text"] as? String ?? LimitHit.reached
                let r = (o["quotaLimits"] as? [String: Any])?["resetsAt"] as? Double
                e.limit = LimitHit(resetsAt: r.map(Date.init(timeIntervalSince1970:)) ?? at.flatMap { resetTime(text, after: $0) }, message: text)
                (e.ended, e.endedAt) = (true, at)
                continue
            }
            if assistant {
                e.limit = nil
                e.ended = false
                e.lastWork = at ?? e.lastWork
                for b in blocks where b["type"] as? String == "tool_use" { (b["id"] as? String).map { open[$0] = (b["name"] as? String ?? "", at ?? .distantPast) } }
                continue
            }
            for b in blocks {
                if let id = b["tool_use_id"] as? String {
                    open[id] = nil
                    e.lastWork = at ?? e.lastWork
                    e.ended = false
                } else if (b["text"] as? String)?.hasPrefix("[Request interrupted by user") == true {
                    open.removeAll()
                    (e.ended, e.endedAt) = (true, at)
                }
            }
        }
        e.openCalls = open.count
        e.waiting = open.filter { !begun.contains($0.key) }.map(\.value.tool)
        e.running = open.filter { begun.contains($0.key) }.map(\.value.tool)
        return e
    }

    static func codex(_ tail: Data) -> Evidence {
        var e = Evidence()
        var open: Set<String> = []
        for line in tail.split(separator: UInt8(ascii: "\n")) {
            let item = line.has("\"type\":\"response_item\"")
            guard item || line.has("\"type\":\"event_msg\""),
                  let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let p = o["payload"] as? [String: Any], let type = p["type"] as? String else { continue }
            let at = (o["timestamp"] as? String).flatMap(EventLog.date)
            if item {
                guard type != "message" || p["role"] as? String == "assistant" else { continue }
                e.lastWork = at ?? e.lastWork
                (e.ended, e.limit, e.failure) = (false, nil, nil)
                guard let id = p["call_id"] as? String else { continue }
                if type.hasSuffix("_output") { open.remove(id) } else { open.insert(id) }
                continue
            }
            switch type {
            case "task_started":
                e.lastWork = at ?? e.lastWork
                (e.ended, e.limit, e.failure) = (false, nil, nil)
            case "task_complete", "turn_aborted":
                (e.ended, e.endedAt) = (true, at)
                open.removeAll()
                // No hook runs for a turn that failed; this is the only sign of it.
                guard let error = p["error"] as? [String: Any] else { continue }
                let kind = error["codex_error_info"] as? String, text = error["message"] as? String ?? ""
                if kind == "usage_limit_exceeded" {
                    e.limit = LimitHit(resetsAt: at.flatMap { codexReset(text, after: $0) }, message: LimitHit.reached)
                } else {
                    e.failure = LimitHit.error(kind)
                }
            default: break
            }
        }
        e.openCalls = open.count
        return e
    }

    /// "try again at 5:02 PM." or "try again at Jan 3rd, 2027 5:02 PM."
    static func codexReset(_ text: String, after: Date) -> Date? {
        guard let r = text.range(of: "try again at ", options: .backwards) else { return nil }
        let when = text[r.upperBound...].prefix { $0 != "." }.replacingOccurrences(of: "\u{202F}", with: " ")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm a"
        if let t = f.date(from: when) {
            return Calendar.current.nextDate(after: after, matching: Calendar.current.dateComponents([.hour, .minute], from: t), matchingPolicy: .nextTime)
        }
        f.dateFormat = "MMM d, yyyy h:mm a"
        return f.date(from: when.replacingOccurrences(of: "(\\d)(st|nd|rd|th),", with: "$1,", options: .regularExpression))
    }

    /// "resets 3am" or "resets 1:40pm" as the next such local time, for records
    /// that carry only text.
    static func resetTime(_ text: String, after: Date) -> Date? {
        let s = text.lowercased()
        guard let r = s.range(of: "resets ", options: .backwards) else { return nil }
        let word = s[r.upperBound...].prefix { !$0.isWhitespace }
        let pm = word.hasSuffix("pm")
        guard pm || word.hasSuffix("am") else { return nil }
        let n = word.dropLast(2).split(separator: ":")
        guard let h = n.first.flatMap({ Int($0) }), (1...12).contains(h), n.count <= 2 else { return nil }
        let m = n.count == 2 ? Int(n[1]) : 0
        guard let m, (0..<60).contains(m) else { return nil }
        return Calendar.current.nextDate(after: after, matching: DateComponents(hour: h % 12 + (pm ? 12 : 0), minute: m, second: 0),
                                         matchingPolicy: .nextTime)
    }
}

extension Data {
    /// Whether the bytes of `s` occur, without decoding anything.
    func has(_ s: StaticString) -> Bool {
        withUnsafeBytes { memmem($0.baseAddress!, $0.count, s.utf8Start, s.utf8CodeUnitCount) != nil }
    }
}

/// A session's name, looked up when the popover shows it.
public enum Title {
    /// Claude Code keeps a file per running process with the session's name.
    public static func claude(pid: pid_t, _ folder: String) -> String? {
        guard let d = FileManager.default.contents(atPath: "\(folder)/sessions/\(pid).json"),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return clean(o["name"] as? String)
    }

    /// Codex names its threads in one index, newest last.
    public static func codex(session: String, home: String) -> String? {
        for line in Tail.lines("\(home)/.codex/session_index.jsonl").reversed() {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], o["id"] as? String == session else { continue }
            return clean(o["thread_name"] as? String)
        }
        return nil
    }

    private static func clean(_ s: String?) -> String? {
        guard let s = s?.split(whereSeparator: \.isNewline).first.map({ $0.trimmingCharacters(in: .whitespaces) }), !s.isEmpty else { return nil }
        return s
    }
}
