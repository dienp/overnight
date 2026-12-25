import Darwin
import Foundation

/// The overnight log: one JSON object per line in events.jsonl, in the format
/// 0.1 wrote, so old nights stay readable.
public struct EventLog {
    public struct Event {
        public var at: Date
        public var kind: String
        public var text: String
        public var battery: Int?
    }

    /// The most recent run, from "arm" to whatever ended it.
    public struct Summary: Equatable {
        public var from: Date
        /// nil while the run is still going.
        public var to: Date?
        public var held: TimeInterval
        public var worked: TimeInterval
        public var batteryStart: Int?
        public var batteryEnd: Int?
        public var endedBy: String?
    }

    static let maxBytes = 2 * 1024 * 1024
    private static let runEnds: Set<String> = ["disarm", "guard", "helper_lost"]
    public let path: String

    public init(path: String) { self.path = path }

    /// The file is opened for each line: a few dozen a night don't justify
    /// keeping it open.
    public func append(_ kind: String, _ text: String, battery: Int? = nil, at: Date = Date()) {
        var o: [String: Any] = ["ts": Self.stamp(at), "kind": kind, "msg": text]
        o["battery"] = battery
        guard var line = try? JSONSerialization.data(withJSONObject: o, options: .withoutEscapingSlashes) else { return }
        line.append(UInt8(ascii: "\n"))
        var st = stat()
        if stat(path, &st) == 0, st.st_size > Self.maxBytes { trim() }
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        line.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }

    /// Keeps the newer half.
    private func trim() {
        guard let d = FileManager.default.contents(atPath: path),
              let nl = d[(d.count / 2)...].firstIndex(of: UInt8(ascii: "\n")) else { return }
        try? d[(nl + 1)...].write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// Events at or after `since`, oldest first.
    public func read(since: Date) -> [Event] {
        // Lines are in time order, so the newest megabyte covers any window asked for.
        Tail.lines(path, bytes: 1024 * 1024).compactMap { line in
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let ts = (o["ts"] as? String).flatMap(Self.date), ts >= since,
                  let kind = o["kind"] as? String else { return nil }
            return Event(at: ts, kind: kind, text: o["msg"] as? String ?? "", battery: o["battery"] as? Int)
        }
    }

    /// Closes a run that a crash or a power cut left open, as of its last line.
    public func closeOpenRun() {
        let events = read(since: Date() - 48 * 3600)
        guard let s = Self.summarize(events, now: Date()), s.to == nil, let last = events.last else { return }
        append("helper_lost", "Overnight or the Mac stopped unexpectedly.", at: last.at)
    }

    public static func summarize(_ events: [Event], now: Date) -> Summary? {
        guard let start = events.lastIndex(where: { $0.kind == "arm" }) else { return nil }
        var run = events[start...]
        let end = run.firstIndex { runEnds.contains($0.kind) }
        if let end { run = run[...end] }
        let stop = end.map { events[$0].at } ?? now
        return Summary(
            from: events[start].at, to: end.map { events[$0].at },
            held: span(run, "hold_on", "hold_off", stop), worked: span(run, "claude_active", "claude_idle", stop),
            batteryStart: run.lazy.compactMap(\.battery).first, batteryEnd: run.lazy.reversed().compactMap(\.battery).first,
            endedBy: end.map { events[$0].text })
    }

    /// Total time between `on` and `off`, counting an open span up to `stop`.
    private static func span(_ events: ArraySlice<Event>, _ on: String, _ off: String, _ stop: Date) -> TimeInterval {
        var total = 0.0
        var since: Date?
        for e in events {
            if e.kind == on, since == nil {
                since = e.at
            } else if e.kind == off, let s = since {
                total += e.at.timeIntervalSince(s)
                since = nil
            }
        }
        if let since { total += stop.timeIntervalSince(since) }
        return total
    }

    /// Local time with its offset, as chrono wrote it: "2026-12-25T08:00:00.123+07:00".
    static func stamp(_ d: Date) -> String {
        var t = time_t(d.timeIntervalSince1970.rounded(.down))
        var tm = tm()
        localtime_r(&t, &tm)
        let ms = Int((d.timeIntervalSince1970 - Double(t)) * 1000)
        let off = tm.tm_gmtoff / 60
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03d%@%02d:%02d", Int(tm.tm_year) + 1900, tm.tm_mon + 1, tm.tm_mday,
                      tm.tm_hour, tm.tm_min, tm.tm_sec, ms, off < 0 ? "-" : "+", abs(off) / 60, abs(off) % 60)
    }

    /// RFC 3339 with any number of fraction digits, "Z" or an offset. By hand:
    /// ISO8601DateFormatter takes only three digits, and chrono wrote six.
    public static func date(_ s: String) -> Date? {
        let b = Array(s.utf8)
        func n(_ i: Int, _ len: Int) -> Int32? {
            guard i + len <= b.count else { return nil }
            var v: Int32 = 0
            for c in b[i..<i + len] {
                guard (48...57).contains(c) else { return nil }
                v = v * 10 + Int32(c - 48)
            }
            return v
        }
        guard let y = n(0, 4), let mo = n(5, 2), let d = n(8, 2), let h = n(11, 2), let mi = n(14, 2), let sec = n(17, 2) else { return nil }
        var tm = tm()
        tm.tm_year = y - 1900
        tm.tm_mon = mo - 1
        tm.tm_mday = d
        tm.tm_hour = h
        tm.tm_min = mi
        tm.tm_sec = sec
        var i = 19
        var fraction = 0.0, scale = 0.1
        if i < b.count, b[i] == UInt8(ascii: ".") {
            i += 1
            while i < b.count, (48...57).contains(b[i]) {
                fraction += Double(b[i] - 48) * scale
                scale /= 10
                i += 1
            }
        }
        guard i < b.count else { return nil }
        var offset: Int32 = 0
        if b[i] != UInt8(ascii: "Z") {
            guard let oh = n(i + 1, 2), let om = n(i + 4, 2) else { return nil }
            offset = (oh * 60 + om) * 60 * (b[i] == UInt8(ascii: "-") ? -1 : 1)
        }
        return Date(timeIntervalSince1970: Double(timegm(&tm)) - Double(offset) + fraction)
    }
}
