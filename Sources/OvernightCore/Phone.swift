import Foundation

/// Phone alerts through ntfy, an open push service with free phone apps. They
/// repeat what the Mac shows, which never names a session or project.
public enum Phone {
    /// No key press or mouse move for this long counts as away.
    static let awayAfter: TimeInterval = 5 * 60

    /// A topic with a random name, which works like a password there.
    public static func newTopic() -> String {
        // Without look-alikes. 12 of 32 letters is 60 bits.
        let letters = Array("abcdefghijkmnpqrstuvwxyz23456789")
        return "https://ntfy.sh/overnight-" + String((0..<12).map { _ in letters[Int.random(in: 0..<letters.count)] })
    }

    public static func away() -> Bool { Mac.lidClosed() == true && !Mac.desk() || Mac.inputIdle().map { $0 >= awayAfter } ?? false }

    /// `done` gets nil when it was sent, or what went wrong.
    public static func send(_ url: String, _ title: String, _ body: String, done: @escaping (String?) -> Void) {
        guard let (server, topic) = split(url) else {
            return done("That isn\u{2019}t an ntfy topic address. It should look like https://ntfy.sh/your-topic.")
        }
        // ntfy's JSON form goes to the server's root, so a title can hold any text.
        let message = ["topic": topic, "title": title, "message": body, "tags": ["crescent_moon"]] as [String: Any]
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: message), as: UTF8.self)
        Command.run("/usr/bin/curl", ["-fsS", "-m", "10", "-H", "Content-Type: application/json", "--data-binary", "@-", "--", server], input: json) { code, _, err in
            done(code == 0 ? nil : "Couldn\u{2019}t send to \(server): \(reason(err)).")
        }
    }

    /// "curl: (6) Could not resolve host: x" as "Could not resolve host: x".
    static func reason(_ stderr: String) -> String {
        let s = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("curl: ("), let end = s.range(of: ") ") else { return s }
        return String(s[end.upperBound...])
    }

    /// "https://ntfy.sh/topic" as the server and the topic.
    public static func split(_ url: String) -> (server: String, topic: String)? {
        var u = Substring(url.trimmingCharacters(in: .whitespacesAndNewlines))
        while u.hasSuffix("/") { u = u.dropLast() }
        guard let scheme = ["https://", "http://"].first(where: u.hasPrefix),
              let slash = u.lastIndex(of: "/"), u.distance(from: u.startIndex, to: slash) > scheme.count else { return nil }
        let topic = u[u.index(after: slash)...]
        guard (1...64).contains(topic.count), topic.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 })
        else { return nil }
        return (String(u[..<slash]), String(topic))
    }
}
