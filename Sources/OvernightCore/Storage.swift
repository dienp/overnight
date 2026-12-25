import Foundation

/// Where disk space piles up on a Mac that runs coding agents. Overnight only
/// measures; cleaning up is Claude's job, in Terminal, where you can watch.
public enum Storage {
    public struct Item {
        public var label: String
        public var path: String
        public var bytes: Int64
    }

    static let places: [(String, String)] = [
        ("Xcode DerivedData", "Library/Developer/Xcode/DerivedData"),
        ("iOS simulators", "Library/Developer/CoreSimulator"),
        ("iOS device support", "Library/Developer/Xcode/iOS DeviceSupport"),
        ("Android SDK", "Library/Android/sdk"),
        ("Gradle caches", ".gradle/caches"),
        ("uv cache", ".cache/uv"),
        ("npm cache", ".npm"),
        ("pnpm store", "Library/pnpm/store"),
        ("Playwright browsers", "Library/Caches/ms-playwright"),
        ("Claude worktrees", "Documents/Git/__worktrees"),
        ("Claude Code transcripts", ".claude/projects"),
        ("Claude app data", "Library/Application Support/Claude"),
        ("Codex sessions", ".codex/sessions"),
    ]

    /// Measures every place with one `du`, biggest first. Takes up to a minute.
    public static func scan(home: String, done: @escaping ([Item]) -> Void) {
        let found = places.filter { access("\(home)/\($0.1)", F_OK) == 0 }
        guard !found.isEmpty else { return done([]) }
        // du exits with an error when it can't read some folder, and still prints the totals.
        Command.run("/usr/bin/du", ["-sk"] + found.map { "\(home)/\($0.1)" }, quiet: true) { _, out, _ in done(parse(out, home: home)) }
    }

    static func parse(_ out: String, home: String) -> [Item] {
        out.split(separator: "\n").compactMap { line -> Item? in
            guard let tab = line.firstIndex(of: "\t"), let kb = Int64(line[..<tab].trimmingCharacters(in: .whitespaces)),
                  let place = places.first(where: { line[line.index(after: tab)...] == "\(home)/\($0.1)" }) else { return nil }
            return Item(label: place.0, path: "~/" + place.1, bytes: kb * 1024)
        }.sorted { $0.bytes > $1.bytes }
    }

    public static func claude(home: String) -> String? {
        [home + "/.local/bin/claude", home + "/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { access($0, X_OK) == 0 }
    }

    /// Opens Claude Code in Terminal with the request.
    public static func cleanUp(home: String, data: String, prompt: String, done: @escaping (String?) -> Void) {
        guard let claude = claude(home: home) else {
            return done("Couldn\u{2019}t find the claude command. Install Claude Code or put it on your PATH.")
        }
        let path = data + "/cleanup.command"
        let script = "#!/bin/zsh -l\n# Written by Overnight: asks Claude Code to free up disk space.\ncd \"$HOME\"\nexec \(Command.quote(claude)) \(Command.quote(prompt))\n"
        do { try Data(script.utf8).write(to: URL(fileURLWithPath: path), options: .atomic) } catch { return done(error.localizedDescription) }
        chmod(path, 0o700)
        Command.run("/usr/bin/open", ["-a", "Terminal", path]) { code, _, _ in done(code == 0 ? nil : "Terminal didn\u{2019}t open.") }
    }
}
