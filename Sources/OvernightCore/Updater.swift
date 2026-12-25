import Foundation

public struct Release: Equatable {
    public let version: String
    public let url: URL
    public let signature: String
    /// The release page. `latest.json` isn't signed, so treat it as untrusted.
    public let notes: String

    public init(version: String, url: URL, signature: String, notes: String) {
        self.version = version
        self.url = url
        self.signature = signature
        self.notes = notes
    }
}

public enum UpdateError: Error, LocalizedError, Equatable {
    case network(String)
    case badFeed
    case badSignature
    case badArchive(String)
    case notNewer
    case needsMacOS(String)
    case busy
    case notAnApp
    case translocated
    case notWritable(String)
    /// The swap failed halfway and the old app couldn't be put back: where it is.
    case notRestored(String)
    case system(Int32)

    public var errorDescription: String? {
        switch self {
        case .network(let why): return "Couldn't download from GitHub: \(why)."
        case .badFeed: return "GitHub's answer about the latest version couldn't be read."
        case .badSignature: return "The update's signature doesn't match, so it wasn't installed."
        case .badArchive(let why): return "The update is damaged, so it wasn't installed: \(why)."
        case .notNewer: return "The update isn't newer than this version, so it wasn't installed."
        case .needsMacOS(let version): return "The update needs macOS \(version) or later."
        case .busy: return "Overnight can update once it stops keeping the Mac awake."
        case .notAnApp: return "This copy of Overnight isn't an app, so it can't update itself."
        case .translocated:
            return "macOS is running Overnight from a temporary place. Move Overnight to your Applications folder, open it from there and update again."
        case .notWritable(let folder):
            return "Overnight isn't allowed to replace itself in \(folder). Download the new version from github.com/dienp/overnight/releases and replace it by hand."
        case .notRestored(let path): return "The update failed and Overnight couldn't be put back. Move it back from \(path)."
        case .system(let code): return "The update couldn't be installed: \(String(cString: strerror(code)))."
        }
    }
}

/// New versions from GitHub Releases. Downloads with the curl that ships with
/// macOS: one request every six hours doesn't justify an HTTP stack in memory.
public enum Updater {
    public static let endpoint = URL(string: "https://github.com/dienp/overnight/releases/latest/download/latest.json")!
    /// The other half of the TAURI_SIGNING_PRIVATE_KEY secret.
    static let publicKey = "dW50cnVzdGVkIGNvbW1lbnQ6IG1pbmlzaWduIHB1YmxpYyBrZXk6IDNGN0YxQjdFNTM3NkY4NDUKUldSRitIWlRmaHQvUHluNk1uMEhudTRFSmducnluZTdFdG45WWt4Z0RZejl2bGVhTXFCUkphMXYK"
    static let bundleID = "dev.local.overnight"

    /// Asks for the latest release. nil means `current` is up to date.
    public static func check(current: String, completion: @escaping (Result<Release?, Error>) -> Void) {
        inBackground(completion) {
            let release = try parse(curl(endpoint, "-m", "30", limit: 64 * 1024))
            return isNewer(release.version, than: current) ? release : nil
        }
    }

    /// Downloads, verifies and swaps in `r`. The old app stays untouched until
    /// the swap, right before which `mayInstall` is asked on the main thread.
    public static func install(_ r: Release, bundle: URL, mayInstall: @escaping () -> Bool,
                               completion: @escaping (Result<Void, Error>) -> Void) {
        inBackground(completion) {
            try replace(bundle, with: r, download: { url, file in
                _ = try curl(url, "-m", "900", "--speed-limit", "1000", "--speed-time", "60",
                             "--max-filesize", "100000000", "-o", file.path, limit: 64 * 1024)
            }, mayInstall: { DispatchQueue.main.sync(execute: mayInstall) })
        }
    }

    /// Starts the app at `bundle` once this process is gone, so quit next.
    public static func relaunch(bundle: URL) {
        // In a session of its own, or launchd ends it with the app when the
        // app was opened at login.
        let script = "i=0; while kill -0 $1 2>/dev/null; do [ $((i+=1)) -gt 300 ] && exit; sleep 0.1; done; exec /usr/bin/open -n \"$2\""
        _ = try? spawn("/bin/sh", ["-c", script, "sh", String(getpid()), bundle.path], flags: POSIX_SPAWN_SETSID)
    }

    public static func isNewer(_ a: String, than b: String) -> Bool {
        guard let a = numbers(a), let b = numbers(b) else { return false }
        return b.lexicographicallyPrecedes(a)
    }

    // MARK: - Steps

    static func parse(_ json: Data) throws -> Release {
        #if arch(arm64)
        let platform = "darwin-aarch64"
        #else
        let platform = "darwin-x86_64"
        #endif
        guard let feed = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let version = feed["version"] as? String, numbers(version) != nil,
              let build = (feed["platforms"] as? [String: Any])?[platform] as? [String: Any],
              let url = (build["url"] as? String).flatMap(URL.init(string:)), url.scheme == "https",
              let signature = build["signature"] as? String
        else { throw UpdateError.badFeed }
        return Release(version: version, url: url, signature: signature, notes: feed["notes"] as? String ?? "")
    }

    static func replace(_ bundle: URL, with r: Release, publicKey: String = publicKey,
                        download: (URL, URL) throws -> Void, mayInstall: () -> Bool) throws {
        let bundle = bundle.resolvingSymlinksInPath()
        let current = try installedVersion(bundle)
        guard isNewer(r.version, than: current) else { throw UpdateError.notNewer }
        let signature = try Minisign(r.signature, publicKey: publicKey)
        // latest.json isn't signed, but the version in the comment is: an old
        // release can't pass for a new one.
        for field in signature.comment.split(separator: "\t") where field.hasPrefix("version:") {
            guard field.dropFirst(8) == r.version else { throw UpdateError.badSignature }
        }

        // On the app's volume, so moving the new app into place is a rename.
        let files = FileManager.default
        let work = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true)
        var keep = false
        defer { if !keep { try? files.removeItem(at: work) } }

        let archive = work.appendingPathComponent("Overnight.app.tar.gz")
        try download(r.url, archive)
        try signature.verify(archive)
        let new = try unpack(archive, in: work.appendingPathComponent("new"), version: r.version)
        guard mayInstall() else { throw UpdateError.busy }
        do {
            try swap(new, bundle, backup: work.appendingPathComponent("old.app"))
        } catch let error as UpdateError {
            if case .notRestored = error { keep = true }
            throw error
        }
        // Launch Services reads the new Info.plist when the date changes.
        utimes(bundle.path, nil)
    }

    /// The version of the app to replace, once it's clear that it can be.
    private static func installedVersion(_ bundle: URL) throws -> String {
        if bundle.path.contains("/AppTranslocation/") { throw UpdateError.translocated }
        guard let version = info(bundle)["CFBundleShortVersionString"] as? String else { throw UpdateError.notAnApp }
        // Moving a folder elsewhere takes write access to the folder too.
        let folder = bundle.deletingLastPathComponent().path
        guard access(folder, W_OK) == 0, access(bundle.path, W_OK) == 0 else { throw UpdateError.notWritable(folder) }
        return version
    }

    /// Extracts a verified archive into `folder` and checks that what's in it
    /// is Overnight `version`, intact and able to run here.
    static func unpack(_ archive: URL, in folder: URL, version: String) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try checked("/usr/bin/tar", ["-xzf", archive.path, "-C", folder.path])

        let app = folder.appendingPathComponent("Overnight.app")
        let executable = app.appendingPathComponent("Contents/MacOS/overnight")
        guard try files.contentsOfDirectory(atPath: folder.path) == ["Overnight.app"],
              try files.attributesOfItem(atPath: app.path)[.type] as? FileAttributeType == .typeDirectory,
              try files.attributesOfItem(atPath: executable.path)[.type] as? FileAttributeType == .typeRegular,
              access(executable.path, X_OK) == 0
        else { throw UpdateError.badArchive("it doesn't hold just Overnight.app") }

        let info = info(app)
        guard info["CFBundleIdentifier"] as? String == bundleID, info["CFBundleExecutable"] as? String == "overnight" else {
            throw UpdateError.badArchive("it holds another app")
        }
        guard info["CFBundleShortVersionString"] as? String == version else {
            throw UpdateError.badArchive("it holds another version")
        }
        if let needed = info["LSMinimumSystemVersion"] as? String {
            let n = needed.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
            guard ProcessInfo.processInfo.isOperatingSystemAtLeast(
                OperatingSystemVersion(majorVersion: n[0], minorVersion: n[1], patchVersion: n[2])) else {
                throw UpdateError.needsMacOS(needed)
            }
        }
        try checked("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        return app
    }

    /// Puts `new` where `old` is, in one step where the disk can (APFS), so
    /// there's never no app. Elsewhere `old` moves to `backup` first, and back
    /// if `new` can't take its place.
    static func swap(_ new: URL, _ old: URL, backup: URL, atomically: Bool = true) throws {
        if atomically {
            if renamex_np(new.path, old.path, UInt32(RENAME_SWAP)) == 0 { return }
            guard [ENOTSUP, EOPNOTSUPP, ENOSYS, EINVAL].contains(errno) else { throw renameError(old) }
        }
        guard rename(old.path, backup.path) == 0 else { throw renameError(old) }
        guard rename(new.path, old.path) == 0 else {
            let error = renameError(old)
            throw rename(backup.path, old.path) == 0 ? error : UpdateError.notRestored(backup.path)
        }
    }

    private static func renameError(_ app: URL) -> UpdateError {
        [EACCES, EPERM, EROFS].contains(errno) ? .notWritable(app.deletingLastPathComponent().path) : .system(errno)
    }

    /// Read from disk each time: `Bundle` would remember the old app's.
    private static func info(_ app: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        else { return [:] }
        return plist as? [String: Any] ?? [:]
    }

    private static func numbers(_ version: String) -> [UInt]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { UInt($0) }
        return parts.count == 3 && numbers.count == 3 ? numbers : nil
    }

    private static func inBackground<T>(_ completion: @escaping (Result<T, Error>) -> Void, _ work: @escaping () throws -> T) {
        DispatchQueue.global(qos: .utility).async {
            let result = Result(catching: work)
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: - Commands

    /// -q leaves out ~/.curlrc, which could change what comes back.
    private static func curl(_ url: URL, _ options: String..., limit: Int) throws -> Data {
        let (status, output) = try run("/usr/bin/curl", ["-q", "-gfsSL", "--proto", "=https", "--proto-redir", "=https",
                                                         "--max-redirs", "5", "--connect-timeout", "15"]
            + options + ["--url", url.absoluteString], limit: limit)
        guard status == 0 else {
            // "curl: (6) Could not resolve host: github.com"
            let line = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let why = line.hasPrefix("curl: (") ? line.components(separatedBy: ") ").dropFirst().joined(separator: ") ") : "the answer was too long"
            throw UpdateError.network(why)
        }
        return output
    }

    private static func checked(_ tool: String, _ arguments: [String]) throws {
        let (status, output) = try run(tool, arguments, limit: 64 * 1024)
        guard status == 0 else {
            let line = String(decoding: output, as: UTF8.self).split(separator: "\n").first.map(String.init)
            throw UpdateError.badArchive(line ?? "\(tool) failed")
        }
    }

    /// Runs a command to its end and returns what it wrote, errors included.
    private static func run(_ tool: String, _ arguments: [String], limit: Int) throws -> (Int32, Data) {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { throw UpdateError.system(errno) }
        let reader = FileHandle(fileDescriptor: ends[0], closeOnDealloc: true)
        let started = Result { try spawn(tool, arguments, output: ends[1]) }
        close(ends[1])
        let pid = try started.get()
        var output = Data()
        while let more = try? reader.read(upToCount: 64 * 1024), !more.isEmpty {
            output += more
            if output.count > limit { kill(pid, SIGKILL); break }
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        return (status, output)
    }

    /// The child gets no open files but these, least of all instance.lock: a
    /// child holding it would keep the new copy from starting.
    private static func spawn(_ tool: String, _ arguments: [String], output: Int32? = nil, flags: Int32 = 0) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, output ?? 0, 1)
        posix_spawn_file_actions_adddup2(&actions, output ?? 0, 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | flags))

        var argv = ([tool] + arguments).map { strdup($0) }
        defer { argv.forEach { free($0) } }
        argv.append(nil)
        var pid: pid_t = 0
        let error = posix_spawn(&pid, tool, &actions, &attributes, argv, environ)
        guard error == 0 else { throw UpdateError.system(error) }
        return pid
    }
}
