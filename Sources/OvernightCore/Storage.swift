import Foundation

/// Where disk space piles up on a Mac that runs coding agents. Overnight only
/// measures; cleaning up is for one of your agents, where you can watch.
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
        ("Git worktrees", "Documents/Git/__worktrees"),
        ("Cursor worktrees", ".cursor/worktrees"),
        ("Claude sessions", ".claude/projects"),
        ("Claude app data", "Library/Application Support/Claude"),
        ("Codex sessions", ".codex/sessions"),
        ("Codex app data", "Library/Application Support/Codex"),
        ("Cursor app data", "Library/Application Support/Cursor"),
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

    /// For whichever agent you paste it into.
    public static let cleanupPrompt = """
    Free up disk space on this Mac. If you have a skill for this, use it.
    1. Measure what takes up the most space. Start with what can be downloaded or built again: package and build caches, old simulators, emulators and SDKs, unused Docker data, and worktrees whose work is merged.
    2. Show me a list with the sizes and what I would lose, and wait for my OK before you delete anything.
    3. Leave my source code, unpushed work, settings, credentials and agent sessions alone.
    4. When you're done, tell me how much space is free.
    """
}
