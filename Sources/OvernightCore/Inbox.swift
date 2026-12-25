import Darwin
import Foundation

/// Where the hook drops its messages: one small file per session, renamed into
/// place. The kernel says when the folder changes, and only changed files are
/// read. Also watches each agent's process, so a crash ends its sessions too.
public final class Inbox {
    let dir: String
    /// New messages, in the order they were written.
    public var received: ([Message]) -> Void = { _ in }
    /// An agent's process is gone.
    public var exited: (pid_t) -> Void = { _ in }

    private var watch: DispatchSourceFileSystemObject?
    private var files: [String: (written: Int64, pid: pid_t)] = [:]
    private var processes: [pid_t: DispatchSourceProcess] = [:]

    public init(dir: String) { self.dir = dir }

    public var running: Bool { watch != nil }

    /// Starts watching, and reads what's already there. Without the folder no
    /// agent is connected, and there's nothing to watch.
    public func start() {
        guard watch == nil else { return scan() }
        let fd = open(dir, O_EVTONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        w.setEventHandler { [weak self] in
            guard let self, let w = self.watch else { return }
            if w.data.contains(.write) { self.scan() } else { self.stop() }
        }
        w.setCancelHandler { close(fd) }
        w.resume()
        watch = w
        scan()
    }

    public func stop() {
        watch?.cancel()
        watch = nil
        processes.values.forEach { $0.cancel() }
        processes = [:]
        files = [:]
    }

    private func scan() {
        guard let d = opendir(dir) else { return stop() }
        defer { closedir(d) }
        var messages: [Message] = []
        while let e = readdir(d) {
            let name = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
            guard !name.hasPrefix(".") else { continue }
            var st = stat()
            guard fstatat(dirfd(d), name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_mode & S_IFMT == S_IFREG else { continue }
            let written = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
            if files[name]?.written == written { continue }
            guard st.st_size < 16 * 1024, let data = FileManager.default.contents(atPath: dir + "/" + name),
                  let m = Message(Substring(decoding: data, as: UTF8.self)) else {
                unlinkat(dirfd(d), name, 0)
                continue
            }
            // Left over from a process that's gone.
            if m.pid > 1, !Processes.alive(m.pid, started: m.started) {
                unlinkat(dirfd(d), name, 0)
                files[name] = nil
                messages.append(m.ending)
                continue
            }
            if m.signal == .ended {
                unlinkat(dirfd(d), name, 0)
                files[name] = nil
            } else {
                files[name] = (written, m.pid)
                follow(m.pid)
            }
            messages.append(m)
        }
        guard !messages.isEmpty else { return }
        messages.sort { $0.at < $1.at }
        received(messages)
    }

    /// Tells when `pid` exits.
    public func follow(_ pid: pid_t) {
        guard pid > 1, processes[pid] == nil else { return }
        let p = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        p.setEventHandler { [weak self] in
            guard let self else { return }
            self.processes.removeValue(forKey: pid)?.cancel()
            for (name, f) in self.files where f.pid == pid {
                unlink(self.dir + "/" + name)
                self.files[name] = nil
            }
            self.exited(pid)
        }
        p.resume()
        processes[pid] = p
    }
}

/// While an agent waits for your approval, tells when it starts a process or
/// writes to its transcript. No agent reports that you allowed something, and
/// you may close the lid right after you did.
public final class Stirs {
    /// The session, and whether it wrote rather than started something.
    public var stirred: (Agent, String, Bool) -> Void = { _, _, _ in }
    /// By session, and the subagent that asks.
    private var watching: [String: [DispatchSourceProtocol]] = [:]
    public init() {}

    public func follow(_ sessions: Sessions) {
        let asking = sessions.all.filter { $0.asks && $0.midTurn }
        if asking.isEmpty, watching.isEmpty { return }
        func key(_ s: Session) -> String { s.id + (s.asker ?? "") }
        let now = Set(asking.map(key))
        for (id, sources) in watching where !now.contains(id) {
            sources.forEach { $0.cancel() }
            watching[id] = nil
        }
        for s in asking where watching[key(s)] == nil {
            var sources: [DispatchSourceProtocol] = []
            if s.pid > 1, s.agent != .window { sources.append(DispatchSource.makeProcessSource(identifier: s.pid, eventMask: .fork, queue: .main)) }
            for path in [s.transcript, s.asker] {
                guard let fd = path.map({ open($0, O_EVTONLY | O_CLOEXEC) }), fd >= 0 else { continue }
                let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend], queue: .main)
                w.setCancelHandler { close(fd) }
                sources.append(w)
            }
            for source in sources {
                let wrote = source is DispatchSourceFileSystemObject
                source.setEventHandler { [weak self] in self?.stirred(s.agent, s.id, wrote) }
                source.resume()
            }
            watching[key(s)] = sources
        }
    }
}

private extension Message {
    /// The same session, ended.
    var ending: Message {
        var m = self
        m.event = "SessionEnd"
        m.sub = nil
        return m
    }
}

/// Claude Code's own list of running sessions. Read once when Overnight starts
/// or connects, for the ones that were already working: their next event would
/// otherwise be their last.
public enum Running {
    public static func claude(_ folder: String) -> (working: [Message], versions: [String]) {
        let dir = folder + "/sessions"
        var working: [Message] = [], versions: [String] = []
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".json") {
            guard let pid = pid_t(f.dropLast(5)), let start = Processes.start(pid), let d = FileManager.default.contents(atPath: dir + "/" + f),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let id = o["sessionId"] as? String else { continue }
            if let v = o["version"] as? String { versions.append(v) }
            // A pid that was used again belongs to something else.
            if let began = o["startedAt"] as? Double, abs(began / 1000 - Double(start)) > 60 { continue }
            guard o["status"] as? String == "busy" else { continue }
            var m = Message()
            m.pid = pid
            m.started = start
            m.session = id
            m.at = Date()
            m.cwd = o["cwd"] as? String
            m.transcript = m.cwd.map { cwd in
                let project = String(cwd.unicodeScalars.map { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil) ? Character($0) : "-" })
                return "\(folder)/projects/\(project)/\(id).jsonl"
            }
            working.append(m)
        }
        return (working, versions)
    }
}
