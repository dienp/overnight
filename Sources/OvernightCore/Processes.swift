import Darwin
import Foundation

/// The processes under an agent. Asked for only before letting the Mac sleep,
/// and on turns that went quiet, never on a timer.
public enum Processes {
    public static func alive(_ pid: pid_t, started: Int64) -> Bool {
        guard pid > 1 else { return false }
        guard let s = start(pid) else { return false }
        return started == 0 || s == started
    }

    /// Start time in Unix seconds, nil when there's no such process.
    public static func start(_ pid: pid_t) -> Int64? {
        var i = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &i, size) == size, i.pbi_status != UInt32(SZOMB) else { return nil }
        return Int64(i.pbi_start_tvsec)
    }

    /// 0 when there's no such process.
    public static func parent(_ pid: pid_t) -> pid_t {
        var i = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        return proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &i, size) == size ? pid_t(i.pbsi_ppid) : 0
    }

    /// `pid` and everything it started, itself first. Depth-first with a cap, so a
    /// process table changing underneath can't loop.
    static func tree(_ pid: pid_t) -> [pid_t] {
        var all = [pid]
        var i = 0
        while i < all.count, all.count < 1024 {
            all += children(all[i])
            i += 1
        }
        return all
    }

    private static func children(_ pid: pid_t) -> [pid_t] {
        [pid_t](unsafeUninitializedCapacity: 256) { buf, count in
            count = min(max(0, Int(proc_listchildpids(pid, buf.baseAddress, Int32(256 * MemoryLayout<pid_t>.size)))), 256)
        }
    }

    /// CPU time the tree has used so far, in seconds. Two of these a while apart
    /// give its load.
    public static func cpu(_ pid: pid_t) -> Double {
        var ticks: UInt64 = 0
        for p in tree(pid) {
            var i = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            if proc_pidinfo(p, PROC_PIDTASKINFO, 0, &i, size) == size { ticks += i.pti_total_user + i.pti_total_system }
        }
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(ticks) * Double(tb.numer) / Double(tb.denom) / 1e9
    }

    /// Whether the agent started anything after `date`: an approved command, say.
    public static func startedChild(of pid: pid_t, after date: Date, atLeast age: TimeInterval = 0) -> Bool {
        // An unknown process is 0, whose tree is everything.
        guard pid > 1 else { return false }
        let after = Int64(date.timeIntervalSince1970) + 1
        let before = Int64(Date().timeIntervalSince1970 - age)
        // Its own children only: what an older background job starts is the job's.
        return children(pid).contains { start($0).map { $0 > after && $0 <= before } ?? false }
    }

    /// The executable's path.
    public static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
    }
}

/// Runs a command without waiting for it. `done` gets its exit code and output
/// on the main queue. `quiet` drops what it says about errors.
public enum Command {
    public static func run(_ path: String, _ args: [String], input: String? = nil, quiet: Bool = false, done: ((Int32, String, String) -> Void)? = nil) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = done == nil ? nil : Pipe(), err = done == nil || quiet ? nil : Pipe(), stdin = input == nil ? nil : Pipe()
        p.standardOutput = out ?? FileHandle.nullDevice
        p.standardError = err ?? FileHandle.nullDevice
        p.standardInput = stdin ?? FileHandle.nullDevice
        do { try p.run() } catch {
            DispatchQueue.main.async { done?(-1, "", error.localizedDescription) }
            return
        }
        if let stdin, let input {
            // A message is far smaller than a pipe's buffer, so this can't block.
            try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        guard let done, let out else { return }
        // Short outputs only: everything run here prints a line or two.
        DispatchQueue.global(qos: .utility).async {
            let o = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let e = err.map { String(decoding: $0.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) } ?? ""
            p.waitUntilExit()
            DispatchQueue.main.async { done(p.terminationStatus, o, e) }
        }
    }

    public static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
