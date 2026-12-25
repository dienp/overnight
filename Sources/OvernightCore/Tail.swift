import Darwin
import Foundation

/// Reads the end of a file that may be hundreds of megabytes long.
public enum Tail {
    public static func read(_ path: String, bytes: Int = 256 * 1024) -> Data? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        let from = max(0, Int(st.st_size) - bytes)
        var data = Data(count: Int(st.st_size) - from)
        let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(from)) }
        guard n >= 0 else { return nil }
        data.count = n
        // The first line is cut off unless the read started at the top.
        if from > 0, let nl = data.firstIndex(of: UInt8(ascii: "\n")) { return data[(nl + 1)...] }
        return data
    }

    public static func lines(_ path: String, bytes: Int = 256 * 1024) -> [Data.SubSequence] {
        read(path, bytes: bytes)?.split(separator: UInt8(ascii: "\n")) ?? []
    }

    /// When the file was last written.
    public static func modified(_ path: String) -> Date? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
    }
}
