import Foundation

/// What a session is doing, as far as you're concerned.
public enum Activity {
    case idle, working
    /// Waits for your answer, or for you to allow something.
    case question, approval
    /// Hit a usage limit and should go on by itself after the reset.
    case paused
    /// Stopped on a limit or an error, and needs you to go on.
    case stopped
}

public struct Session {
    public let agent: Agent
    public let id: String
    public var pid: pid_t
    public var started: Int64
    public var cwd: String?
    public var transcript: String?

    public internal(set) var activity = Activity.idle
    /// When `activity` last changed.
    public internal(set) var since: Date
    /// Work it left running after its turn.
    public internal(set) var background = false
    /// The turn ended a moment ago, and Overnight hasn't made sure yet.
    public internal(set) var settling = false
    public internal(set) var limit: LimitHit?

    var turn: String?
    /// When it started, which `since` doesn't tell once it has asked something.
    var turnBegan: Date
    /// The turn's closing message asks something.
    var closing = false
    /// It asked in the middle of a turn, so the turn goes on once you answer.
    var midTurn = false
    /// The transcript of the subagent that asked, if one did.
    var asker: String?
    /// The tool that needs your approval.
    var tool: String?
    /// It has waited long enough to say so.
    public internal(set) var announced = false
    /// When to look, after it did something while waiting for you.
    var stirred = Date.distantPast
    /// The last event, or later proof of work. Moves along while the Mac
    /// sleeps, because the agent couldn't have done anything then.
    var seen: Date
    var lastEvent = Date.distantPast
    /// When to look at this session again without an event.
    var check: Date?
    var cpu: (at: Date, used: Double)?
    /// Something it started was still busy at the last look.
    var busy = false
    /// Until when an idle session is still looked at, in case it goes on.
    var watchUntil = Date.distantPast
    /// When the Mac last woke, for a reset that passed while it slept.
    var woke = Date.distantPast
    /// Cursor and Grok's app share one connection; the process tells them apart.
    private let cursor: Bool
    public var name: String { cursor ? "Cursor" : agent.name }

    /// Keeps the Mac awake in the agents mode.
    public var holds: Bool { activity == .working || settling || background || subagents }
    /// Waits for you, while other subagents or commands of it go on.
    public internal(set) var subagents = false
    public var asks: Bool { activity == .question || activity == .approval }
    public var project: String? { cwd.map { ($0 as NSString).lastPathComponent } }

    init(_ m: Message) {
        agent = m.agent
        id = m.session
        pid = m.pid
        started = m.started
        cursor = m.agent == .window && Processes.path(m.pid)?.contains("/Cursor.app/") == true
        since = m.at
        seen = m.at
        turnBegan = m.at
    }

    mutating func become(_ a: Activity, _ at: Date) {
        if a != activity { since = at }
        activity = a
        announced = false
        settling = false
        subagents = false
        asker = nil
        tool = nil
        busy = false
        cpu = nil
        if a != .paused, a != .stopped { limit = nil }
        if a == .working { background = false }
        switch a {
        case .idle: check = background ? at : nil // background work needs its end set
        case .working: check = at + (agent == .codex ? 2 * 60 : Sessions.look)
        case .question, .approval: check = at + Sessions.askAfter
        case .paused: check = at + 2 // the transcript has the reset time by then
        case .stopped: check = at + Sessions.missedFor
        }
    }
}

/// Where Sessions looks things up. Tests hand in their own.
public struct Evidences {
    public var read: (String, Agent) -> Evidence? = Evidence.read
    /// When the transcript, or one of its subagents', was last written.
    public var modified: (String, Agent) -> Date? = Evidence.written
    /// The same for the subagents alone, without the one that asks.
    public var subagents: (String, String?) -> Date? = { Evidence.subagents($0, except: $1) }
    public var cpu: (pid_t) -> Double = Processes.cpu
    public var startedChild: (pid_t, Date, TimeInterval) -> Bool = Processes.startedChild
    public init() {}
}

/// Every session that reported in, and the rules for what its events mean.
/// Events do the work; `check` only covers what no event reports: an approval
/// you gave, a turn that died quietly, a hook that made an agent go on after
/// it said it had stopped.
public struct Sessions {
    /// How often a working session that says nothing is looked at.
    static let look: TimeInterval = 5 * 60
    /// A question answered right away isn't worth a notification.
    static let askAfter: TimeInterval = 30
    /// A command that has run this long isn't just a hook or a status line.
    static let command: TimeInterval = 5
    /// From the end of a turn until it counts as done.
    static let settle: TimeInterval = 60
    /// CPU is measured over this long.
    static let sample: TimeInterval = 15
    /// This much of a core, by an agent and what it started, is work.
    static let busy = 0.2
    /// The longest a silent command or background work keeps the Mac awake.
    static let quietFor: TimeInterval = 2 * 3600
    /// How long after a reset a session has to go on by itself.
    static let resumeGrace: TimeInterval = 10 * 60
    /// How long a stopped session keeps asking for you: into the morning.
    static let missedFor: TimeInterval = 12 * 3600
    /// Subagents that wrote this recently are still at it.
    static let subagentsFor: TimeInterval = 5 * 60
    /// An agent that a hook sent back to work can take a while to show it.
    static let afterwards: TimeInterval = 10 * 60

    public private(set) var all: [Session] = []
    public var idleAfter: TimeInterval = 15 * 60
    public var evidence = Evidences()

    public init() {}

    public var holding: Bool { all.contains(where: \.holds) }
    public var needsYou: Int { all.reduce(0) { $0 + ($1.asks ? 1 : 0) } }
    public var nextCheck: Date? { all.lazy.compactMap(\.check).min() }

    /// Applies one event.
    public mutating func apply(_ m: Message) {
        guard let signal = m.signal else { return }
        var i = all.firstIndex { $0.id == m.session && $0.agent == m.agent }
        if signal == .ended {
            if let i { all.remove(at: i) }
            return
        }
        if i == nil {
            all.append(Session(m))
            i = all.count - 1
        }
        var s = all[i!]
        defer { all[i!] = s }
        // Two hooks can finish in the other order than they started.
        guard m.at >= s.lastEvent else { return }
        s.lastEvent = m.at
        let moved = m.pid != s.pid && m.pid != 0
        if m.pid != 0 { (s.pid, s.started) = (m.pid, m.started) }
        s.cwd = m.cwd ?? s.cwd
        s.transcript = m.transcript ?? s.transcript
        // An end that belongs to an earlier turn: the next prompt overtook it.
        switch signal {
        case .stopped, .cancelled, .failed:
            if let turn = m.turn, let now = s.turn, turn != now { return }
        default: break
        }
        s.seen = m.at
        switch signal {
        case .start:
            // Also sent in the middle of a turn, after compacting. Only a new
            // process means the old turn is gone.
            if moved {
                s.background = false
                s.become(.idle, m.at)
            }
        case .prompt:
            s.turn = m.turn
            s.turnBegan = m.at
            s.closing = false
            s.become(.working, m.at)
        case .question, .approval:
            // Claude reports the same dialog twice, the second time as a notification.
            // A second request means the first one was answered.
            if !s.asks || m.event == "PermissionRequest" && s.activity == .approval {
                s.become(signal == .question ? .question : .approval, m.at)
                s.since = m.at
                s.asker = m.sub.map { Evidence.subagent($0, of: s.transcript ?? "") }
                s.tool = m.tool
                // Until the first look says more.
                s.subagents = m.subagent
            }
            s.midTurn = true
        // While a subagent waits in the background, the session itself goes on.
        case .resumed: if s.activity != .working, s.asker == nil || m.subagent { s.become(.working, m.at) }
        case .limitResumed:
            s.turnBegan = m.at
            s.become(.working, m.at)
        case .closingQuestion: s.closing = true
        case .stopped(background: true) where s.asker != nil: s.background = true
        case .stopped(let background):
            s.become(s.closing ? .question : .idle, m.at)
            s.since = m.at // it can stop twice, with a hook that sent it back in between
            s.midTurn = false
            s.background = background
            s.settling = true
            s.check = m.at + Self.askAfter
            s.closing = false
        case .cancelled:
            s.become(.idle, m.at)
            s.background = false
            s.closing = false
        case .idle:
            if s.activity == .working || s.asks && s.asker == nil { s.become(.idle, m.at) }
        case .failed(let usageLimit):
            s.become(usageLimit ? .paused : .stopped, m.at)
            s.limit = LimitHit(resetsAt: nil, message: usageLimit
                ? "\(s.agent.name) hit a usage limit."
                : "It stopped on an error\(m.error.map { " (\($0.replacingOccurrences(of: "_", with: " ")))" } ?? "").")
        case .limitStuck:
            let hit = s.limit
            s.become(.stopped, m.at)
            s.limit = LimitHit(resetsAt: hit?.resetsAt, message: hit?.message ?? "\(s.agent.name) hit a usage limit.")
        case .ended: break
        }
    }

    /// A session found some other way than an event: one that was already
    /// working when Overnight connected, or that it took for idle. Its next
    /// event takes over.
    public mutating func adopt(_ m: Message) {
        if let i = all.firstIndex(where: { $0.id == m.session && $0.agent == m.agent }) {
            guard all[i].activity == .idle, !all[i].settling, m.at > all[i].lastEvent + Self.settle else { return }
            all[i].seen = m.at
            all[i].turnBegan = m.at
            return all[i].become(.working, m.at)
        }
        var s = Session(m)
        s.cwd = m.cwd
        s.transcript = m.transcript
        s.become(.working, m.at)
        all.append(s)
    }

    public mutating func remove(pid: pid_t) { all.removeAll { $0.pid == pid } }
    public mutating func remove(_ a: Agent) { all.removeAll { $0.agent == a } }

    /// The Mac was asleep for `time`. That isn't silence.
    public mutating func slept(_ time: TimeInterval, now: Date) {
        for i in all.indices {
            all[i].woke = now
            all[i].cpu = nil
            if all[i].holds { all[i].seen = min(now, all[i].seen + time) }
        }
    }

    /// Drops sessions that have been idle for longer than anyone looks back.
    public mutating func forget(before: Date) { all.removeAll { !$0.holds && $0.activity == .idle && $0.seen < before } }

    /// Looks at every session whose time has come. Returns the ones that have
    /// been waiting for you long enough to say so.
    public mutating func check(now: Date) -> [Session] {
        var asking: [Session] = []
        for i in all.indices {
            guard let due = all[i].check, due <= now else { continue }
            all[i].check = nil
            if all[i].settling { settle(&all[i], now) }
            switch all[i].activity {
            case .working where !all[i].settling: work(&all[i], now)
            case .question, .approval:
                if !all[i].settling { ask(&all[i], now) }
                // Older ones are from before Overnight was looking.
                if all[i].asks, !all[i].announced, now >= all[i].since + Self.askAfter {
                    all[i].announced = true
                    if now.timeIntervalSince(all[i].since) < 30 * 60 { asking.append(all[i]) }
                }
            case .paused, .stopped: limited(&all[i], now)
            case .idle where !all[i].settling: revive(&all[i], now)
            default: break
            }
            if all[i].background, !all[i].settling {
                // Nothing reports background work that never comes back.
                let end = all[i].seen + Self.quietFor
                if now >= end { all[i].background = false } else { all[i].check = min(all[i].check ?? end, end) }
            }
        }
        return asking
    }

    /// The turn said it ended. It counts as done unless the agent went on
    /// anyway, or something it started is still busy.
    private func settle(_ s: inout Session, _ now: Date) {
        if let last = wentOn(s, since: s.lastEvent) {
            s.become(.working, now)
            s.seen = max(s.seen, last)
            return
        }
        let stopped = s.seen
        let next = stopped + Self.settle
        // Long over already when it's an event from before Overnight started.
        if s.agent != .window, s.pid > 1, now < stopped + (s.busy ? Self.quietFor : 5 * 60) {
            // The editor around Cursor's agent is busy either way, so its CPU says nothing.
            if now < next - Self.sample { return s.check = next - Self.sample }
            let used = evidence.cpu(s.pid)
            guard let before = s.cpu, now >= before.at + Self.sample - 1 else {
                s.cpu = (now, used)
                return s.check = now + Self.sample
            }
            if used - before.used >= Self.busy * now.timeIntervalSince(before.at) {
                s.cpu = nil
                s.busy = true
                return s.check = now + Self.settle
            }
        } else if now < next {
            return s.check = next
        }
        s.cpu = nil
        s.busy = false
        s.settling = false
        if s.asks { return s.check = now }
        // Once more while the engine still holds, and then a few times.
        s.watchUntil = stopped + Self.afterwards
        s.check = now + 40
    }

    /// The agent's own work after `since`, if it did any and hasn't ended it.
    private func wentOn(_ s: Session, since: Date) -> Date? {
        guard let t = s.transcript else { return nil }
        if let e = evidence.read(t, s.agent) { return e.ended ? nil : e.lastWork.flatMap { $0 > since + 5 ? $0 : nil } }
        // Cursor and Grok finish writing after they report the end.
        return evidence.modified(t, s.agent).flatMap { $0 > since + 20 ? $0 : nil }
    }

    /// An idle session that may have gone on without an event.
    private func revive(_ s: inout Session, _ now: Date) {
        if let last = wentOn(s, since: s.since) {
            s.become(.working, now)
            s.seen = last
        } else if now < s.watchUntil {
            s.check = now + 2 * 60
        }
    }

    /// A turn that ended without saying so, as far as anyone can tell.
    private func giveUp(_ s: inout Session, _ now: Date) {
        s.become(.idle, now)
        s.watchUntil = now + Self.quietFor
        s.check = now + 2 * 60
    }

    /// A turn that hasn't said anything for a while.
    private func work(_ s: inout Session, _ now: Date) {
        s.check = now + Self.look
        let written = s.transcript.flatMap { evidence.modified($0, s.agent) }
        if let written, written > s.seen { s.seen = written }
        let quiet = now.timeIntervalSince(s.seen)
        if quiet < 2 * 60 {
            // Codex has no hook for a turn that failed, so its silence is checked sooner.
            if s.agent == .codex { s.check = s.seen + 2 * 60 }
            return s.cpu = nil
        }
        var e = s.transcript.flatMap { evidence.read($0, s.agent) }
        // The end of an earlier turn, with nothing written in this one yet.
        if let end = e?.endedAt, end < s.turnBegan - 1 {
            e?.ended = false
            e?.limit = nil
            e?.failure = nil
        }
        if let hit = e?.limit {
            s.become(.paused, now)
            s.limit = hit
            return limited(&s, now)
        }
        if let failure = e?.failure {
            s.become(.stopped, now)
            return s.limit = LimitHit(resetsAt: nil, message: failure)
        }
        if e?.ended == true { return s.become(.idle, now) }
        if quiet < idleAfter { return }
        if quiet < Self.quietFor {
            // A command can run for an hour without a word.
            if e?.openCalls ?? 0 > 0 { return }
            // Codex always records the end of a turn, so without one it's thinking.
            if e != nil, s.agent == .codex { return }
            if e == nil, s.agent == .window || written == nil || evidence.startedChild(s.pid, s.since, 0) { return }
        }
        if s.agent != .window, s.pid > 1 {
            let used = evidence.cpu(s.pid)
            guard let before = s.cpu else {
                s.cpu = (now, used)
                return s.check = now + Self.sample
            }
            s.cpu = nil
            if used - before.used >= Self.busy * now.timeIntervalSince(before.at) { return }
        }
        giveUp(&s, now)
    }

    /// The agent started or wrote something while it waits for you: it may have
    /// got its answer. Returns whether to look at it sooner. `soon` is false
    /// when nobody is at the Mac to answer.
    public mutating func stir(_ agent: Agent, _ id: String, wrote: Bool, soon: Bool = true, _ now: Date) -> Bool {
        guard let i = all.firstIndex(where: { $0.id == id && $0.agent == agent && $0.asks && $0.midTurn }) else { return false }
        let wait = !soon ? 60 : wrote ? 1 : Self.command + 1
        // It writes as a command starts, too, and that shows only later.
        all[i].stirred = max(all[i].stirred, now + max(wait, Self.command + 1))
        let look = now + wait
        if let check = all[i].check, check <= look { return false }
        all[i].check = look
        return true
    }

    /// You answered, so it goes on.
    private func answered(_ s: inout Session, _ now: Date) {
        // The turn itself ended before; its subagent is the background work.
        let background = s.background
        s.become(background ? .idle : .working, now)
        s.background = background
        s.seen = now
    }

    /// A question or an approval no event has answered. Agents don't report an
    /// approval, but it shows: the call gets a result, or a command starts.
    private func ask(_ s: inout Session, _ now: Date) {
        let since = s.since
        s.subagents = false
        if s.midTurn {
            let main = s.transcript.flatMap { evidence.read($0, s.agent) }
            let its = s.asker == nil ? main : s.asker.flatMap { evidence.read($0, s.agent) }
            // While the call still waits, what else gets written is about others.
            let waits = its.map { e in s.tool.map(e.waiting.contains) ?? (!e.began.isEmpty && !e.waiting.isEmpty) } ?? false
            // Claude records when a call begins, which is once you've allowed it.
            // A call it wrote later isn't the one that asked.
            if its?.began.contains(where: { [tool = s.tool] in
                (tool == nil || $0.tool == tool) && $0.written <= since && $0.began > since + (waits ? 1 : 0)
            }) == true { return answered(&s, now) }
            let last = waits ? nil : its?.lastWork
                ?? (its == nil && s.asker == nil ? s.transcript.flatMap { evidence.modified($0, s.agent) }.map { $0 - 5 } : nil)
            // Other calls and subagents that go on. A new command may be theirs.
            let others = s.transcript.flatMap { evidence.subagents($0, s.asker) }.map { $0 > now - Self.subagentsFor } ?? false
                || main.map { e in
                    s.asker == nil ? !e.running.isEmpty
                        : e.openCalls > 1 || e.running.contains { $0 != "Agent" && $0 != "Task" }
                            || !e.ended && e.lastWork.map { $0 > now - Self.subagentsFor } ?? false
                } ?? false
            // Codex's app runs all its sessions in one process, so there a new
            // command may be another session's.
            let own = s.agent != .window && all.lazy.filter { [pid = s.pid] in $0.pid == pid }.count == 1
            // Where Claude records that the call hasn't begun, it can't be its.
            let command = own && !(waits && its?.began.isEmpty == false) && evidence.startedChild(s.pid, since, Self.command)
            if last.map({ $0 > since + 2 }) == true || command && !others { return answered(&s, now) }
            s.subagents = (others || command) && now < since + Self.quietFor
        }
        // `stir` brings this forward. By itself it's checked less and less
        // often: the longer it waits, the less it matters.
        s.check = now + min(max(60, now.timeIntervalSince(since) / 2), 10 * 60)
        for t in [s.stirred, since + Self.askAfter] where t > now { s.check = min(s.check!, t) }
        if s.subagents { s.check = min(s.check!, now + 60) }
    }

    private func limited(_ s: inout Session, _ now: Date) {
        let e = s.transcript.flatMap { evidence.read($0, s.agent) }
        if let hit = e?.limit { s.limit = hit }
        if let last = e?.lastWork, e?.limit == nil, last > s.since {
            s.become(e?.ended == true ? .idle : .working, now)
            s.seen = last
            return
        }
        guard s.activity == .paused else {
            // Stopped long enough ago to be yesterday's news.
            if now >= s.since + Self.missedFor { s.become(.idle, now) } else { s.check = s.since + Self.missedFor }
            return
        }
        let hit = s.limit
        guard s.agent == .claude, let reset = hit?.resetsAt else {
            // The others don't go on by themselves, and without a reset nothing does.
            // Claude's record can be a moment late.
            if s.agent == .claude, now < s.since + 10 { return s.check = s.since + 10 }
            s.become(.stopped, now)
            return s.limit = hit
        }
        if now < reset + 60 { return s.check = reset + 60 }
        // A Mac that slept through the reset gives it that long from waking.
        let grace = max(reset, s.woke) + Self.resumeGrace
        if now < grace { return s.check = min(now + 180, grace) }
        s.become(.stopped, now)
        s.limit = hit
        s.since = reset
        s.check = reset + Self.missedFor
        if now >= reset + Self.missedFor { s.become(.idle, now) }
    }
}
