import Foundation

/// The Mac as the engine sees it. Tests hand in their own and move the clock.
public struct World {
    public var now: () -> Date = Date.init
    public var clocks: () -> (awake: TimeInterval, all: TimeInterval) = Mac.clocks
    public var power: () -> Power = Mac.power
    public var thermal: () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }
    /// How hot the Mac is, in °C.
    public var heat: () -> Double? = Mac.temperature
    public var lidClosed: () -> Bool? = Mac.lidClosed
    /// The Mac is in use with its lid closed.
    public var desk: () -> Bool = Mac.desk
    public var sleepDisabled: () -> Bool = Mac.sleepDisabled
    public var userActive: () -> Bool = Mac.userActive
    /// Seconds since the last key press or mouse move.
    public var inputIdle: () -> TimeInterval? = Mac.inputIdle
    public var disk: () -> (free: Int64, total: Int64) = Mac.disk
    /// Creates or removes the file the helper holds by.
    public var setHold: (Bool) -> Void = { _ in }
    /// Tells the helper to let the Mac sleep again and exit.
    public var release: () -> Void = {}
    /// Tells the helper to put the Mac to sleep.
    public var sleep: () -> Void = {}
    public var log: (String, String, Int?) -> Void = { _, _, _ in }
    public var notify: (Alert, String, String) -> Void = { _, _, _ in }
    /// Takes back what was said about the sessions: it's no longer true.
    public var withdraw: () -> Void = {}
    public init() {}
}

/// Decides whether the Mac stays awake. Everything that happens (an agent's
/// event, a power or lid change, a deadline) ends in one `tick`, which looks at
/// the whole picture again. Between ticks nothing runs: `next` says when time
/// alone changes the answer.
public final class Engine {
    static let doneAfterWork: TimeInterval = 5 * 60
    /// The Mac stays awake this long after the last work. With the lid closed
    /// it sleeps the moment it may, and by then a question, a limit or "done"
    /// has to have reached your phone, and the next command in a loop started.
    static let linger: TimeInterval = 60
    /// Work that resumes within this wasn't over, so nobody is told it was.
    static let doneAfter: TimeInterval = 30
    /// The same error again within this isn't news.
    static let sameFor: TimeInterval = 15 * 60
    static let batteryLogEvery: TimeInterval = 30 * 60
    /// No key press or mouse move for this long counts as away.
    static let awayAfter: TimeInterval = 5 * 60
    /// While you're away, how long after one notification about the sessions
    /// the next one waits. It gets longer, because if the first few didn't
    /// bring you back, more won't. Everything in between goes into the next.
    static let gaps: [TimeInterval] = [10 * 60, 30 * 60, 60 * 60]
    static let mismatch = "macOS still reports normal sleep, so closing the lid would sleep the Mac. "
        + "Press Let it sleep, then Keep awake tonight again."

    public var world: World
    public var sessions = Sessions()
    public var settings: Settings { didSet { settingsChanged() } }
    /// No agent reports in: the agents mode can't know when work ends.
    public var connected = false

    public private(set) var armedAt: Date?
    public private(set) var stopsAt: Date?
    public private(set) var holding = false
    public private(set) var power = Power()
    public private(set) var disk: (free: Int64, total: Int64) = (0, 0)
    public private(set) var diskLow = false
    public private(set) var sleepDisabled = false
    public var error: String?
    /// When to tick again if nothing happens first.
    public private(set) var next = Date.distantFuture

    public var armed: Bool { armedAt != nil }
    public var pausing: Bool { pause != nil }
    public private(set) var working = false

    private var workingSince: Date?
    private var workEnded = Date.distantPast
    /// Time spent asleep, as far as it's been told to the sessions.
    private var asleep: TimeInterval?
    /// How long the spell of work that just ended lasted, until its "done" note
    /// goes out or is skipped.
    private var worked: TimeInterval = 0
    private var workedBy: Set<String> = []
    /// The sessions that were working at the last look, or when the last work ended.
    private var holders: Set<String> = []
    /// The sessions that asked something you haven't been told about.
    private var untold: Set<String> = []
    /// Who finished everything, until you've been told.
    private var finished: Set<String>?
    private var toldAt = Date.distantPast
    /// Notifications since you were last at the Mac.
    private var tellings = 0
    /// The last one said that sessions wait for you.
    private var saidAsking = false
    private var warmth: (celsius: Double?, at: Date) = (nil, .distantPast)
    private var lid: Bool?
    private var onAC: Bool?
    private var batteryLogged = Date.distantPast
    private var externalOff = false
    /// Since when macOS reports sleep as on although it's held off.
    private var mismatchSince: Date?
    /// A Sleep now under way: the hold stays off until the Mac has slept and
    /// someone is using it again.
    private var pause: (awake: TimeInterval, all: TimeInterval, slept: Bool)?
    /// The sessions that hit a limit or an error, and what you were told.
    private var told: [String: Told] = [:]
    /// What you were told lately, for sessions that come and go.
    private var said: [Told] = []
    private struct Told {
        var paused: Bool
        var agent: String
        var resetsAt: Date?
        var message: String
        var at: Date
        func same(_ o: Told) -> Bool { (paused, agent, resetsAt, message) == (o.paused, o.agent, o.resetsAt, o.message) }
    }

    public init(world: World, settings: Settings) {
        self.world = world
        self.settings = settings
        settingsChanged()
    }

    private func settingsChanged() {
        sessions.idleAfter = TimeInterval(settings.idleMinutes * 60)
        if armed { stopsAt = settings.nextStop(after: world.now()) }
    }

    // MARK: Your buttons

    /// Call once the helper runs.
    public func arm() {
        let now = world.now()
        armedAt = now
        stopsAt = settings.nextStop(after: now)
        holding = true
        mismatchSince = nil
        error = nil
        batteryLogged = now
        pause = nil
        world.setHold(true)
        let until = stopsAt.map { " until \(Mac.clock($0))" } ?? ""
        world.log("arm", (settings.mode == .night ? "Keeping the Mac awake all night" : "Keeping the Mac awake while agents work") + until,
                  world.power().percent)
        world.log("hold_on", "Holding: the lid can close", nil)
        if working { world.log("claude_active", "\(who(workingNames)) working", nil) }
        tick()
    }

    public func disarm(_ reason: String) {
        error = nil
        end("disarm", reason)
        tick()
    }

    /// The helper is gone without being told to.
    public func helperStopped() {
        guard armed else { return }
        // Killed outright, it can't have turned sleep back on.
        externalOff = world.sleepDisabled()
        let text = externalOff
            ? "The helper was killed and sleep is still turned off, so closing the lid won\u{2019}t sleep the Mac. To repair that, click Keep awake tonight, then Let it sleep."
            : "The helper stopped unexpectedly. Normal sleep is back."
        end("helper_lost", text)
        error = text
        world.notify(.helper, "Overnight stopped keeping the Mac awake", text)
        tick()
    }

    private func end(_ kind: String, _ reason: String) {
        world.release()
        if armed { world.log(kind, reason, power.percent) }
        armedAt = nil
        stopsAt = nil
        holding = false
        pause = nil
    }

    /// Sleeps the Mac once without ending the run.
    public func sleepOnce() {
        guard armed else { return }
        world.setHold(false)
        world.sleep()
        let c = world.clocks()
        pause = (c.awake, c.all, false)
        if holding {
            holding = false
            world.log("hold_off", "Sleep now: Overnight stays on", power.percent)
        }
        error = nil
        tick()
    }

    /// The helper put a hold back that something else had undone.
    public func holdReapplied() {
        world.log("sleep_external", "Sleep was turned back on outside Overnight", power.percent)
        world.notify(.sleepOutside, "Sleep was turned back on outside Overnight",
                     "Overnight has put the hold back, so the lid can stay closed.")
    }

    // MARK: The tick

    public func tick() {
        let now = world.now()
        next = .distantFuture
        func by(_ d: Date?) { if let d, d < next { next = max(d, now + 1) } }

        readings(now)
        let c = world.clocks(), before = asleep
        asleep = c.all - c.awake
        if let before, asleep! - before > 2 {
            sessions.slept(asleep! - before, now: now)
            workingSince = workingSince.map { min(now, $0 + asleep! - before) }
        }
        let asking = sessions.check(now: now)
        sessions.forget(before: now - 12 * 3600)
        activity(now)
        announceLimit(now)
        untold.formUnion(asking.map(\.id))
        // Work that ended in a question or a limit has its own note, so "done" would be wrong.
        if !working, worked > 0, sessions.all.contains(where: { Self.stuck($0) && holders.contains($0.id) }) { worked = 0 }

        if armed {
            if let (alert, reason) = tripped(now) {
                // In this order: the Mac may sleep as soon as it's let go.
                world.notify(alert, "Overnight let the Mac sleep again", reason + leftBehind)
                (untold, finished) = ([], nil)
                end("guard", reason)
            } else {
                let grace = armedAt! + sessions.idleAfter
                let rest = workEnded + Self.linger
                let hold = !stillPausing() && (settings.mode == .night || working || !connected || now < grace || now < rest)
                world.setHold(hold)
                if hold != holding {
                    holding = hold
                    mismatchSince = nil
                    world.log(hold ? "hold_on" : "hold_off", hold ? "Holding: the lid can close" : "Released: the Mac can sleep", power.percent)
                }
                if now >= batteryLogged + Self.batteryLogEvery {
                    if let p = power.percent { world.log("battery", "Battery \(p)%" + (heat.map { ", \(Mac.degrees($0))" } ?? ""), p) }
                    batteryLogged = now
                }
                by(stopsAt)
                if now < grace { by(grace) }
                if now < rest { by(rest) }
                by(batteryLogged + Self.batteryLogEvery)
                if pause != nil { by(now + 15) }
                // A closed Mac warms by about a degree a minute at worst. The
                // further from the limit, the longer the next look can wait.
                if hold, settings.thermalGuard, let t = heat { by(now + min(max((Double(settings.heatLimit) - t) * 30, 60), 600)) }
            }
        }
        if !working, worked > 0 {
            if now >= workEnded + Self.doneAfter { done() } else { by(workEnded + Self.doneAfter) }
        }

        tell(now, by)
        checkSetting(now, by)
        by(sessions.nextCheck)
        by(now + 3600) // disk space, and sleep turned off by something else
    }

    private func readings(_ now: Date) {
        power = world.power()
        let closed = world.lidClosed()
        if let was = lid, let closed, was != closed {
            world.log(closed ? "lid_closed" : "lid_opened", closed ? "Lid closed" : "Lid opened", power.percent)
        }
        lid = closed
        if let was = onAC, was != power.onAC { world.log("power", power.onAC ? "Plugged in" : "Running on battery", power.percent) }
        onAC = power.onAC

        disk = world.disk()
        let low = disk.total > 0 && disk.free < Int64(settings.storageWarnGB) * 1_000_000_000
        if low, !diskLow {
            let free = Self.gb(disk.free)
            world.log("storage_low", "Only \(free) free", nil)
            world.notify(.disk, "Disk space is getting low", "\(free) free. Open Overnight to ask Claude to clean up.")
        }
        diskLow = low
    }

    private var workingNames: Set<String> { Set(sessions.all.lazy.filter(\.holds).map(\.name)) }

    private func activity(_ now: Date) {
        let active = sessions.holding
        if active { holders = Set(sessions.all.lazy.filter(\.holds).map(\.id)) }
        if active { workedBy.formUnion(workingNames) }
        guard active != working else { return }
        working = active
        if active {
            if worked == 0 {
                workingSince = now
                workedBy = workingNames
            }
            worked = 0
            finished = nil
            world.log("claude_active", "\(who(workedBy)) working", nil)
        } else {
            workEnded = now
            worked = workingSince.map { max(1, now.timeIntervalSince($0)) } ?? 0
            world.log("claude_idle", "\(who(workedBy)) done or waiting for you", nil)
        }
    }

    private func done() {
        // Quick replies you're watching aren't worth a notification.
        if worked >= Self.doneAfterWork {
            // An agent whose only sessions wait for you isn't done.
            let stuck = Set(sessions.all.lazy.filter(Self.stuck).map(\.name))
            let names = workedBy.subtracting(stuck.subtracting(sessions.all.lazy.filter { !Self.stuck($0) }.map(\.name)))
            finished = names.isEmpty ? workedBy : names
        }
        worked = 0
    }

    private static func stuck(_ s: Session) -> Bool { s.asks || s.activity == .paused || s.activity == .stopped }

    private func now(isPast t: Date) -> Bool { world.now() >= t }

    /// The reason to stop keeping the Mac awake, worded to read right now and
    /// in the morning.
    private func tripped(_ now: Date) -> (Alert, String)? {
        if let t = stopsAt, now >= t { return (.stopTime, "Reached your \(Mac.clock(t)) stop time.") }
        if let p = power.percent, !power.onAC, p < settings.batteryFloor {
            return (.guardTripped, "The battery dropped to \(p)%, below your \(settings.batteryFloor)% floor.")
        }
        if settings.thermalGuard {
            // Read at most twice a minute, however much the agents report.
            if now >= warmth.at + 30 || now < warmth.at { warmth = (world.heat(), now) }
            if let t = heat, t.rounded() >= Double(settings.heatLimit) {
                return (.guardTripped, "The Mac reached \(Mac.degrees(t)). Your limit is \(Mac.degrees(Double(settings.heatLimit))).")
            }
            // macOS's own word, which counts for more when there's no reading.
            let state = world.thermal()
            if state == .critical || state == .serious && heat == nil { return (.guardTripped, "macOS reported that the Mac was too hot.") }
        }
        return nil
    }

    /// The last reading while the heat limit was watched.
    private var heat: Double? { settings.thermalGuard ? warmth.celsius : nil }

    private func stillPausing() -> Bool {
        guard var p = pause else { return false }
        let c = world.clocks()
        let awake = c.awake - p.awake
        if c.all - p.all - awake >= 15 { p.slept = true }
        pause = p
        if p.slept {
            // A Power Nap wake has the lid shut or the screen off.
            if world.userActive(), lid != true || world.desk() { pause = nil }
        } else if awake >= 60 {
            pause = nil
            error = "The Mac didn't go to sleep, so Overnight is keeping it awake again."
        }
        return pause != nil
    }

    /// Compares what macOS does with what Overnight asked for.
    private func checkSetting(_ now: Date, _ by: (Date?) -> Void) {
        sleepDisabled = world.sleepDisabled()
        if armed, holding {
            externalOff = false
            guard !sleepDisabled else {
                mismatchSince = nil
                if error == Self.mismatch { error = nil }
                return
            }
            // The helper puts a lost hold back within 40 s. This is past that.
            let since = mismatchSince ?? now
            mismatchSince = since
            if now >= since + 50 {
                error = Self.mismatch
                by(now + 60)
            } else {
                by(since + 50)
            }
            return
        }
        if error == Self.mismatch { error = nil }
        // A helper that just let go takes a moment.
        let off = sleepDisabled && !armed && !releasing
        if off, !externalOff {
            world.log("sleep_external", "Sleep was turned off outside Overnight", power.percent)
            world.notify(.sleepOutside, "Sleep was turned off outside Overnight",
                         "Closing the lid won't sleep the Mac, and Overnight's battery and heat guards aren't watching. "
                             + "To undo it, run sudo pmset -a disablesleep 0 in Terminal.")
        }
        externalOff = off
    }

    /// Set while the helper is starting or finishing, when the setting isn't
    /// Overnight's to explain.
    public var releasing = false

    // MARK: Notes

    /// Nobody is at the Mac: its lid is shut, or it has had no input for a while.
    public var away: Bool { lid == true && !world.desk() || world.inputIdle() ?? 0 >= Self.awayAfter }

    /// The sessions that started waiting for you after `date`.
    public func waiting(since date: Date) -> Int {
        sessions.all.reduce(0) { $0 + ($1.since > date && ($1.asks && $1.announced || $1.activity == .stopped) ? 1 : 0) }
    }

    /// Says what the sessions are up to, all of them in one notification. While
    /// you're away the first comes at once, and later ones are held back and
    /// gathered. One always goes out before the Mac sleeps.
    private func tell(_ now: Date, _ by: (Date?) -> Void) {
        let asks = sessions.all.filter(\.asks)
        untold.formIntersection(asks.map(\.id))
        if saidAsking, asks.isEmpty {
            saidAsking = false
            world.withdraw()
        }
        if !settings.wants(.asks) { untold = [] }
        if !settings.wants(.done) { finished = nil }
        guard !untold.isEmpty || finished != nil else { return }
        let idle = world.inputIdle() ?? 0, away = away
        if !away {
            tellings = 0
            if settings.asksInMenuBar {
                // Half an hour at the Mac is long enough to have seen it.
                let seen = asks.filter { $0.since < now - 30 * 60 }.map(\.id)
                untold.subtract(seen)
                // If you leave before you answer, you still hear about it.
                if !untold.isEmpty { by(now + max(Self.awayAfter - idle, 1)) }
                if finished == nil { return }
            }
        }
        // With the lid shut the Mac sleeps as soon as it may, and then says nothing.
        var last = false
        if armed, holding, settings.mode == .agents, connected, !working, lid == true, !world.desk() {
            let t = max(armedAt! + sessions.idleAfter, workEnded + Self.linger) - 30
            last = now >= t
            if !last { by(t) }
        }
        let due = toldAt + Self.gaps[min(tellings, Self.gaps.count - 1)]
        guard last || now >= due else { return by(due) }

        // What happened since you left, or what's new if you're here.
        let left = away ? now - idle : now
        let asked = asks.filter { untold.contains($0.id) || $0.since > left }
        let quiet = sessions.all.filter { !$0.holds && $0.activity == .idle && $0.since > left }.count
        let others = sessions.all.filter { s in s.holds && !asked.contains { $0.id == s.id } }.count
        // At the Mac the questions stay in the menu bar.
        let quietly = !away && settings.asksInMenuBar
        if let finished, untold.isEmpty || quietly {
            let waiting = sessions.all.filter { $0.asks || $0.activity == .stopped }.count
            world.notify(.done, "\(who(finished)) done", rest(0, quiet > 1 ? quiet : 0)
                + (waiting == 0 ? "" : waiting == 1 ? " Another session still needs you." : " \(waiting) other sessions still need you."))
        } else {
            let (title, body) = Self.words(asked)
            world.log("claude_asks", title, nil)
            world.notify(.asks, title, "\(body) \(rest(others, quiet))")
            saidAsking = true
        }
        if !quietly { untold = [] }
        finished = nil
        toldAt = now
        tellings += 1
    }

    private static func words(_ asking: [Session]) -> (String, String) {
        let n = asking.count, approvals = asking.lazy.filter { $0.activity == .approval }.count
        let agents = Dictionary(grouping: asking, by: \.name).map { ($0.key, $0.value.count) }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }
        if n == 1 {
            return approvals == 1 ? ("\(agents[0].0) needs your approval", "It can\u{2019}t go on until you allow something.")
                : ("\(agents[0].0) is asking you something", "It can\u{2019}t go on until you reply.")
        }
        let what = approvals == n ? "They wait for your approval." : approvals == 0 ? "They wait for your answer." : "They wait for an answer or approval."
        return agents.count == 1 ? ("\(n) \(agents[0].0) sessions need you", what)
            : ("\(n) sessions need you", agents.map { "\($0.0) \($0.1)" }.joined(separator: ", ") + ".")
    }

    /// "2 others are still working, 4 finished."
    private func rest(_ others: Int, _ finished: Int) -> String {
        let done = finished == 0 ? "" : "\(finished) finished"
        if others > 0 { return "\(others) \(others == 1 ? "other is" : "others are") still working\(done.isEmpty ? "" : ", \(done)")." }
        let sleeps = armed && settings.mode == .agents && connected && now(isPast: armedAt! + sessions.idleAfter)
        return (done.isEmpty ? "" : done + ". ") + "Nothing is left running\(sleeps ? ", so the Mac can sleep now" : "")."
    }

    /// What a run that ends early leaves behind.
    private var leftBehind: String {
        let working = sessions.all.filter(\.holds).count, waiting = sessions.all.filter { $0.asks || $0.activity == .stopped }.count
        let parts = [working == 0 ? nil : "\(working) still working", waiting == 0 ? nil : "\(waiting) waiting for you"].compactMap { $0 }
        return parts.isEmpty ? "" : " Sessions: \(parts.joined(separator: ", "))."
    }

    /// The sessions a limit or an error stopped, as one thing to say.
    public struct LimitView: Equatable {
        public var paused: Bool
        public var agents: Set<String>
        public var resetsAt: Date?
        public var message: String
        public var count: Int
    }

    /// Waiting sessions come before stopped ones; the latest reset is the one to wait for.
    public var limit: LimitView? {
        let paused = sessions.all.contains { $0.activity == .paused }
        let hit = sessions.all.filter { $0.activity == (paused ? .paused : .stopped) }
        return Self.view(hit, paused)
    }

    private static func view(_ hit: [Session], _ paused: Bool) -> LimitView? {
        guard let latest = hit.max(by: { $0.limit?.resetsAt ?? .distantPast < $1.limit?.resetsAt ?? .distantPast }) else { return nil }
        return LimitView(paused: paused, agents: Set(hit.map(\.name)), resetsAt: latest.limit?.resetsAt,
                         message: latest.limit?.message ?? "", count: hit.count)
    }

    /// Whether Claude Code goes on by itself after a reset. Asked only when it matters.
    public var autoContinue: () -> Bool = { true }

    private func announceLimit(_ now: Date) {
        let hit = sessions.all.filter { $0.activity == .paused || $0.activity == .stopped }
        said.removeAll { max($0.at, $0.resetsAt ?? .distantPast) < now - Self.sameFor }
        if hit.isEmpty, told.isEmpty { return }
        // A stop that got old, or a session you closed, isn't news.
        let on = sessions.all.filter { s in s.holds && told[s.id] != nil && !hit.contains { $0.name == s.name } }
        if !on.isEmpty {
            world.log("limit_cleared", "\(list(Set(on.map(\.name))).0) continued"
                + (on.contains { told[$0.id]?.resetsAt != nil } ? " after the usage limit reset" : ""), nil)
        }
        // One that went on and stops again is news.
        for s in on { told[s.id].map { t in said.removeAll { $0.same(t) } } }
        told = told.filter { id, _ in hit.contains { $0.id == id } }

        var paused: [Session] = [], missed: [Session] = [], stopped: [Session] = []
        for s in hit {
            // The record with the reset time can be a moment late.
            if s.activity == .paused, s.limit?.resetsAt == nil { continue }
            let t = Told(paused: s.activity == .paused, agent: s.name, resetsAt: s.limit?.resetsAt, message: s.limit?.message ?? "", at: now)
            let before = told[s.id]
            if let before, before.paused == t.paused { continue }
            // One limit or outage stops every session of an agent. Once is enough.
            told[s.id] = t
            let known = said.contains { $0.same(t) }
            said.removeAll { $0.same(t) }
            said.append(t)
            if known { continue }
            if t.paused { paused.append(s) } else if before != nil, t.resetsAt != nil { missed.append(s) } else { stopped.append(s) }
        }
        if let v = Self.view(paused, true) {
            let (names, _) = list(v.agents), at = v.resetsAt.map(Mac.clock) ?? "an unknown time"
            world.log("limit_hit", "\(names) hit a usage limit, resets at \(at)", nil)
            world.notify(.limitHit, "\(names) hit a usage limit", autoContinue()
                ? "It resets at \(at), and \(names) should continue by itself then."
                : "It resets at \(at). Auto-continue is off in Claude Code, so it won't continue by itself.")
        }
        if let v = Self.view(missed, false), let at = v.resetsAt.map(Mac.clock) {
            let (names, _) = list(v.agents)
            world.log("limit_missed", "\(names) didn't continue after the \(at) reset", nil)
            world.notify(.limitMissed, "\(names) didn't continue after the reset",
                         "Open the session and send \u{201C}continue\u{201D}. Overnight shows how to make it continue by itself next time.")
        }
        if let v = Self.view(stopped, false) {
            let (names, _) = list(v.agents)
            world.log("limit_missed", "\(names) stopped: \(v.message)", nil)
            world.notify(.limitMissed, "\(names) stopped", v.message
                + (v.resetsAt.map { " It resets at \(Mac.clock($0)). Then open the session and send \u{201C}continue\u{201D}." } ?? ""))
        }
    }

    /// "Claude is", "Claude and Codex are".
    private func who(_ agents: Set<String>) -> String {
        let (names, many) = list(agents)
        return "\(names) \(many ? "are" : "is")"
    }

    /// "Claude", "Claude and Codex" or "Claude, Codex and Grok", and whether that's several.
    func list(_ agents: Set<String>) -> (String, Bool) {
        let names = agents.sorted()
        guard let last = names.last else { return ("Your agent", false) }
        return (names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last, names.count > 1)
    }

    // MARK: Words for the popover

    public var status: (title: String, detail: String) {
        guard armed else {
            return externalOff
                ? ("Sleep is turned off", "Something other than Overnight turned it off. Closing the lid won\u{2019}t sleep the Mac, "
                    + "and Overnight\u{2019}s battery and heat guards aren\u{2019}t watching.")
                : ("Normal sleep", "Closing the lid puts the Mac to sleep.")
        }
        let stop = stopsAt.map(Mac.clock), idle = settings.idleMinutes
        if pausing { return ("Going to sleep", "Overnight stays on and keeps the Mac awake again once you\u{2019}re back.") }
        if !holding {
            let why = sessions.needsYou > 0 ? "An agent is waiting for you"
                : limit?.paused == true ? "\(list(limit!.agents).0) paused on a usage limit" : "Nothing is running"
            return ("The Mac can sleep", "\(why), so closing the lid sleeps the Mac. If an agent starts working while the lid is open, "
                + "Overnight keeps it awake again.")
        }
        if settings.mode == .night { return ("Awake all night", "The lid can close. Stays awake until \(stop ?? "you stop it").") }
        if !connected {
            return ("Awake until \(stop ?? "you stop it")", "No agent is connected, so Overnight can\u{2019}t tell when the work is done. The lid can close.")
        }
        if sessions.needsYou > 0 {
            return ("An agent needs you", working ? "Other work is still running, so the Mac stays awake until it finishes."
                : "The Mac sleeps if nothing else starts in the next few minutes.")
        }
        if working {
            let names = list(workingNames)
            return ("Awake while \(names.0) work\(names.1 ? "" : "s")", "The lid can close. The Mac sleeps once the work is done"
                + (stop.map { ", or at \($0)." } ?? "."))
        }
        return ("Awake, waiting for work", "The Mac sleeps if no agent starts within \(idle) min of turning this on.")
    }

    public static func gb(_ bytes: Int64) -> String { "\(Int((Double(bytes) / 1e9).rounded())) GB" }
}
