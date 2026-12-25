import Foundation

/// Adds to and removes from a JSON file without rewriting it. Agents' settings
/// files are the user's: their order, spacing and everything Overnight doesn't
/// know stays byte for byte. Parsing and re-serializing would lose all of that.
struct JSONText {
    struct Broken: Error {}

    private(set) var bytes: [UInt8]

    init(_ data: Data) throws {
        bytes = Array(data)
        // Foundation also reads UTF-16 and UTF-32. This doesn't.
        guard !bytes.contains(0), try JSONSerialization.jsonObject(with: data) is [String: Any] else { throw Broken() }
    }

    /// A member of an object, or an element of an array, by byte position.
    struct Item {
        var key: String?
        /// From the key, or the value when there's none.
        var start: Int
        var value: Range<Int>
    }

    /// The outermost value.
    var root: Range<Int> { value(at: skip(bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)) }

    // The text is known to be valid JSON, so the scanner only has to find ends.

    private func skip(_ i: Int) -> Int {
        var i = i
        while i < bytes.count, bytes[i] == 0x20 || (0x09...0x0D).contains(bytes[i]) { i += 1 }
        return i
    }

    private func value(at i: Int) -> Range<Int> {
        var j = i
        switch bytes[i] {
        case UInt8(ascii: "\""):
            j += 1
            while bytes[j] != UInt8(ascii: "\"") { j += bytes[j] == UInt8(ascii: "\\") ? 2 : 1 }
            return i..<j + 1
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            var depth = 0
            repeat {
                switch bytes[j] {
                case UInt8(ascii: "\""): j = value(at: j).upperBound - 1
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                default: break
                }
                j += 1
            } while depth > 0
            return i..<j
        default:
            while j < bytes.count, !",]} \t\r\n".utf8.contains(bytes[j]) { j += 1 }
            return i..<j
        }
    }

    func items(of container: Range<Int>) -> [Item] {
        let object = bytes[container.lowerBound] == UInt8(ascii: "{")
        guard object || bytes[container.lowerBound] == UInt8(ascii: "[") else { return [] }
        var out: [Item] = []
        var i = skip(container.lowerBound + 1)
        while i < container.upperBound - 1 {
            var item = Item(key: nil, start: i, value: value(at: i))
            if object {
                item.key = try? JSONSerialization.jsonObject(with: Data(bytes[item.value]), options: .fragmentsAllowed) as? String
                item.value = value(at: skip(skip(item.value.upperBound) + 1))
            }
            out.append(item)
            i = skip(item.value.upperBound)
            if bytes[i] == UInt8(ascii: ",") { i = skip(i + 1) }
        }
        return out
    }

    func member(_ key: String, of object: Range<Int>) -> Range<Int>? { items(of: object).last { $0.key == key }?.value }

    func decoded(_ r: Range<Int>) -> Any? { try? JSONSerialization.jsonObject(with: Data(bytes[r]), options: .fragmentsAllowed) }

    /// The spaces or tabs at the start of the line `i` is on.
    private func indent(at i: Int) -> [UInt8] {
        let line = (bytes[..<i].lastIndex(of: 0x0A) ?? -1) + 1
        return Array(bytes[line...].prefix { $0 == 0x20 || $0 == 0x09 })
    }

    /// Adds `element` at the end of an object or array, laid out like its neighbours.
    mutating func append(_ element: String, to container: Range<Int>) {
        let close = container.upperBound - 1
        let outer = indent(at: container.lowerBound)
        let existing = items(of: container)
        let last = existing.last
        // Files are indented by two spaces unless they show otherwise.
        let unit: [UInt8] = root.lowerBound < bytes.count ? items(of: root).first.map { indent(at: $0.start) }.flatMap { $0.isEmpty ? nil : $0 } ?? [0x20, 0x20] : [0x20, 0x20]
        let inner = last.map { indent(at: $0.start) }.flatMap { $0.count > outer.count ? $0 : nil } ?? outer + unit
        let lines = element.split(separator: "\n", omittingEmptySubsequences: false).map { line -> [UInt8] in
            // The element is written with two spaces a level.
            let level = line.prefix { $0 == " " }.count / 2
            return inner + (0..<level).flatMap { _ in unit } + Array(line.drop { $0 == " " }.utf8)
        }
        var new: [UInt8] = last == nil ? [0x0A] : [UInt8(ascii: ","), 0x0A]
        new += lines.joined(separator: [0x0A])
        let from = last?.value.upperBound ?? container.lowerBound + 1
        // What was between the last item and the bracket is kept when it's a
        // line break and an indent; otherwise the bracket gets its own line.
        let gap = bytes[from..<close]
        if last != nil, gap.contains(0x0A) { new += gap } else { new += [0x0A] + outer }
        bytes.replaceSubrange(from..<close, with: new)
    }

    /// Removes one item, and the comma that went with it.
    mutating func remove(_ index: Int, from container: Range<Int>) {
        let all = items(of: container)
        let from: Int, to: Int
        if index > 0 {
            from = all[index - 1].value.upperBound
            to = all[index].value.upperBound
        } else if all.count > 1 {
            from = all[0].start
            to = all[1].start
        } else {
            from = container.lowerBound + 1
            to = container.upperBound - 1
        }
        bytes.removeSubrange(from..<to)
    }
}
