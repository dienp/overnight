import Darwin
import Foundation

/// The agents Overnight can connect to. The raw value is what the hook is
/// given as its first argument, so it's part of the installed hook commands.
public enum Agent: String, CaseIterable {
    case claude
    case codex
    /// Grok Build's terminal UI.
    case grok
    /// Grok Build's Agents Window, and Cursor, which it's built on. Both read
    /// the same hooks file.
    case window

    public var name: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .grok, .window: return "Grok"
        }
    }

    /// Overnight's support for it is young: less tested, and with gaps.
    public var experimental: Bool { self != .claude }

    /// Goes on by itself once a usage limit has reset, and records when that is.
    var resumes: Bool { self == .claude }

    /// What you connect, where one agent has two of them.
    public var product: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .grok: return "Grok Build in the terminal"
        case .window: return "Grok Build app and Cursor"
        }
    }
}

/// One lifecycle event, as the hook wrote it.
public struct Message {
    public var agent = Agent.claude
    public var pid: pid_t = 0
    /// When the process started, in Unix seconds, to tell a reused pid apart.
    public var started: Int64 = 0
    public var at = Date.distantPast
    public var session = ""
    public var event = ""
    public var cwd: String?
    public var transcript: String?
    public var turn: String?
    public var tool: String?
    public var note: String?
    public var error: String?
    public var reason: String?
    public var source: String?
    public var status: String?
    /// The subagent it came from.
    public var sub: String?
    public var subagent: Bool { sub != nil }
    public var background = false
    public var ask = false

    public init() {}

    /// Reads the hook's `key=value` lines. nil without an agent, a session and an event.
    public init?(_ text: Substring) {
        var agent: Agent?
        for line in text.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let value = line[line.index(after: eq)...]
            switch line[..<eq] {
            case "agent": agent = Agent(rawValue: String(value))
            case "pid": pid = pid_t(value) ?? 0
            case "start": started = Int64(value) ?? 0
            case "at": at = Date(timeIntervalSince1970: (Double(value) ?? 0) / 1000)
            case "session": session = String(value)
            case "event": event = String(value)
            case "cwd": cwd = String(value)
            case "transcript": transcript = String(value)
            case "turn": turn = String(value)
            case "tool": tool = String(value)
            case "note": note = String(value)
            case "error": error = String(value)
            case "reason": reason = String(value)
            case "source": source = String(value)
            case "status": status = String(value)
            case "sub": sub = String(value)
            case "background": background = true
            case "ask": ask = true
            default: break
            }
        }
        guard let agent, !session.isEmpty, !event.isEmpty else { return nil }
        self.agent = agent
    }
}

/// What a message means, whichever agent sent it.
public enum Signal: Equatable {
    case start
    case prompt
    case question
    case approval
    /// The user answered, so the turn goes on.
    case resumed
    /// The turn's closing message asks something: it waits once the turn ends.
    case closingQuestion
    case stopped(background: Bool)
    case cancelled
    case failed(usageLimit: Bool)
    case limitResumed
    case limitStuck
    /// The agent says it's sitting at an empty prompt.
    case idle
    case ended
}

extension Message {
    private static let askingTools: Set<String> = ["AskUserQuestion", "ExitPlanMode", "request_user_input"]

    /// nil for events that change nothing.
    public var signal: Signal? {
        // A subagent works inside its parent's turn. Only a question or an
        // approval of its own says something the parent's events don't.
        if subagent, event != "PermissionRequest", event != "Notification" || agent == .grok { return nil }
        switch event {
        case "SessionStart", "sessionStart": return .start
        case "UserPromptSubmit", "beforeSubmitPrompt": return .prompt
        case "PermissionRequest": return tool.map(Self.askingTools.contains) == true ? .question : .approval
        case "PreToolUse": return tool.map(Self.askingTools.contains) == true ? .question : nil
        case "PostToolUse":
            guard let tool else { return nil }
            if Self.askingTools.contains(tool) { return .resumed }
            return ask ? .closingQuestion : nil
        case "Notification":
            switch note {
            case "permission_prompt": return .approval
            case "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input": return .question
            case "idle_prompt": return .idle
            case "quota_auto_resume_fired": return .limitResumed
            case "quota_auto_resume_stale", "quota_auto_resume_disabled": return .limitStuck
            default: return nil
            }
        case "Stop": return .stopped(background: background)
        case "stop":
            if status == "error" { return .failed(usageLimit: false) }
            return status == "completed" || status == nil ? .stopped(background: background) : .cancelled
        case "StopFailure": return .failed(usageLimit: error == "rate_limit")
        case "Interrupt", "StopCancelled": return .cancelled
        case "SessionEnd", "sessionEnd": return .ended
        default: return nil
        }
    }
}
