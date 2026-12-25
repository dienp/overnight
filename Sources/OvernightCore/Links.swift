import Foundation

/// The only addresses Overnight ever opens.
public enum Links {
    public static let docs = "https://dienp.github.io/overnight/"
    public static let repo = "https://github.com/dienp/overnight"

    public static func release(_ version: String) -> String { "\(repo)/releases/tag/v\(version)" }

    /// A new issue with the versions filled in and nothing else: no session,
    /// project or log leaves the Mac this way.
    public static func issue(version: String, macOS: String) -> String {
        let body = "What happened?\n\n\nWhat did you expect instead?\n\n\nOvernight \(version), macOS \(macOS)\n"
        return "\(repo)/issues/new?body=" + body.addingPercentEncoding(withAllowedCharacters: .init(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~"))!
    }
}

/// Open at login, through a LaunchAgent, as 0.1 did it. macOS 13's newer way
/// would leave Macs on 12 out, and old installs with two entries.
public struct Login {
    let plist: String
    let executable: String
    let home: String

    public init(home: String, executable: String) {
        plist = home + "/Library/LaunchAgents/Overnight.plist"
        self.executable = executable
        self.home = home
    }

    public var on: Bool { access(plist, F_OK) == 0 }

    public func set(_ on: Bool) throws {
        guard on else {
            if self.on { try FileManager.default.removeItem(atPath: plist) }
            return
        }
        try FileManager.default.createDirectory(atPath: (plist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let d: [String: Any] = ["Label": "Overnight", "ProgramArguments": [executable], "RunAtLoad": true]
        try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0).write(to: URL(fileURLWithPath: plist), options: .atomic)
    }

    /// Turns it on the first time Overnight runs from an Applications folder,
    /// and only then, so switching it off sticks.
    public func defaultOn(data: String) {
        let marker = data + "/.login-default"
        guard access(marker, F_OK) != 0, inApplications, (try? set(true)) != nil else { return }
        FileManager.default.createFile(atPath: marker, contents: nil)
    }

    var inApplications: Bool { executable.hasPrefix("/Applications/") || executable.hasPrefix(home + "/Applications/") }
}

/// One copy runs at a time. The lock is the open file, so it goes when the
/// process does, and it's the same file 0.1 locks.
public enum Instance {
    /// Waits for a copy that's on its way out, such as after an update. false
    /// when another one stays.
    public static func claim(_ dir: String, wait: TimeInterval = 5) -> Bool {
        let fd = open(dir + "/instance.lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        // Without the file there's no telling; running beats not running.
        guard fd >= 0 else { return true }
        let until = Date() + wait
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, Date() < until else { close(fd); return false }
            usleep(100_000)
        }
        return true
    }
}
