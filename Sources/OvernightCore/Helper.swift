import CommonCrypto
import Darwin
import Foundation

/// Steers the root helper through empty files in a folder only this user can
/// write. After one password prompt the app can hold and release all night.
public final class Helper {
    static let prompt = "Overnight needs your password to keep the Mac awake with the lid closed. It turns this off again when you stop it or quit the app."

    let dir: String
    let binary: String
    public private(set) var pid: pid_t?
    /// The helper exited.
    public var stopped: () -> Void = {}
    /// The helper put back a hold that something else had undone.
    public var reapplied: () -> Void = {}
    private var exit: DispatchSourceProcess?
    private var watch: DispatchSourceFileSystemObject?
    private var held = false
    /// A start asked for while the last helper was finishing.
    private var next: (() -> Void)?
    /// What the app came with, so root never runs something put there since.
    private let sum: String

    public init(dir: String, binary: String) {
        self.dir = dir
        self.binary = binary
        sum = Self.sha256(binary)
    }

    static func sha256(_ path: String) -> String {
        guard let d = FileManager.default.contents(atPath: path) else { return "" }
        var out = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        _ = d.withUnsafeBytes { CC_SHA256($0.baseAddress, CC_LONG(d.count), &out) }
        return out.map { String(format: "%02x", $0) }.joined()
    }

    /// What root runs. The app and the helper in it belong to the user, so any
    /// program of theirs could swap it while the password prompt is up: root
    /// takes a copy nobody else can touch, checks that, and runs that. The
    /// helper removes the copy once it runs.
    static func command(_ binary: String, sum: String, dir: String, app: pid_t, copies: String = "/var/run/overnight.") -> String {
        let q = Command.quote
        return "d=$(/usr/bin/mktemp -d \(q(copies + "XXXXXX"))) || exit 1; "
            + "/bin/cp -X \(q(binary)) \"$d/helper\" && /bin/chmod 500 \"$d/helper\" && "
            + "case $(/usr/bin/env -i /usr/bin/openssl dgst -sha256 -r \"$d/helper\") in \(sum)\\ *) ;; *) false;; esac "
            + "|| { /bin/rm -rf \"$d\"; echo \(changed) >&2; exit 1; }; "
            + "\"$d/helper\" \(q(dir)) \(app) >/dev/null 2>&1 & echo $!"
    }

    private static let changed = "helper-changed"

    private func has(_ name: String) -> Bool { access(dir + "/" + name, F_OK) == 0 }
    private func remove(_ name: String) { unlink(dir + "/" + name) }
    private func put(_ name: String) {
        let fd = open(dir + "/" + name, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if fd >= 0 { close(fd) }
    }

    /// Shows the macOS password prompt and starts the helper. `done` gets nil
    /// once it runs, or what to tell the user.
    public func start(done: @escaping (String?) -> Void) {
        if pid != nil, !has("release") { return done(nil) }
        guard pid == nil else {
            next = { [weak self] in self?.start(done: done) }
            return
        }
        guard !sum.isEmpty else { return done("A part of Overnight is missing. Download it again.") }
        guard mkdir(dir, 0o700) == 0 || errno == EEXIST, chmod(dir, 0o700) == 0 else { return done("Overnight can\u{2019}t create \(dir).") }
        // "pid" is from before 0.2.
        for f in ["release", "sleep", "desk", "reapplied", "failsafe", "pid"] { remove(f) }
        put("hold")
        held = true
        let line = Self.command(binary, sum: sum, dir: dir, app: getpid())
        let script = "do shell script \"\(Self.escape(line))\" with prompt \"\(Self.escape(Self.prompt))\" with administrator privileges"
        Command.run("/usr/bin/osascript", ["-e", script]) { [self] code, out, err in
            guard code == 0, let p = pid_t(out.trimmingCharacters(in: .whitespacesAndNewlines)), p > 1 else {
                remove("hold")
                held = false
                return done(err.contains("-128") ? "Cancelled. The Mac will sleep normally."
                    : err.contains(Self.changed) ? "Overnight changed on disk since it was opened. Quit it, open it again and try once more."
                    : err.isEmpty ? "The helper didn\u{2019}t start." : err.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            adopt(p)
            // Gone already: something is wrong with it, not with the night.
            if !Self.runs(p) {
                gone()
                return done("The helper didn\u{2019}t start. Normal sleep is back.")
            }
            done(nil)
        }
    }

    /// Root's processes can't be asked much, but a signal says whether one exists.
    static func runs(_ p: pid_t) -> Bool { kill(p, 0) == 0 || errno == EPERM }

    func adopt(_ p: pid_t) {
        pid = p
        let e = DispatchSource.makeProcessSource(identifier: p, eventMask: .exit, queue: .main)
        e.setEventHandler { [weak self] in
            guard let self, self.pid != nil else { return }
            self.gone()
            self.stopped()
            let start = self.next
            self.next = nil
            start?()
        }
        e.resume()
        exit = e
        let fd = open(dir, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        w.setEventHandler { [weak self] in
            guard let self, self.has("reapplied") else { return }
            self.remove("reapplied")
            self.reapplied()
        }
        w.setCancelHandler { close(fd) }
        w.resume()
        watch = w
    }

    private func gone() {
        pid = nil
        exit?.cancel()
        exit = nil
        watch?.cancel()
        watch = nil
        held = false
        for f in ["hold", "release", "sleep", "desk", "reapplied", "failsafe"] { remove(f) }
    }

    public func hold(_ on: Bool) {
        guard on != held || on != has("hold") else { return }
        held = on
        if on {
            put("hold")
            remove("desk")
        } else {
            markDesk()
            remove("hold")
        }
    }

    public func sleep() { put("sleep") }

    /// Lets the Mac sleep again. The helper exits once that's done.
    public func release() {
        held = false
        if pid != nil { markDesk() }
        remove("hold")
        if pid != nil { put("release") }
    }

    /// Letting go of the hold must not put a Mac used as a desktop to sleep.
    private func markDesk() { desk() ? put("desk") : remove("desk") }

    var desk: () -> Bool = Mac.desk

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
