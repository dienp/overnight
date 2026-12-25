import CryptoKit
import Foundation

/// A minisign signature (https://jedisct1.github.io/minisign/) the way Tauri
/// writes it: the signature file in base64, checked against a public key file
/// in base64.
struct Minisign {
    /// The signed comment: tab-separated `name:value` fields.
    let comment: String
    private let key: Curve25519.Signing.PublicKey
    private let signature: Data
    private let prehashed: Bool

    /// Checks everything that doesn't need the file: that `publicKey` made this
    /// signature, and that its comment is the one that was signed.
    init(_ signature: String, publicKey: String) throws {
        guard let keyLines = Self.lines(publicKey), keyLines.count >= 2,
              let key = Data(base64Encoded: keyLines[1]), key.count == 42, key.prefix(2) == Data("Ed".utf8),
              let lines = Self.lines(signature), lines.count >= 4,
              let signed = Data(base64Encoded: lines[1]), signed.count == 74,
              lines[2].hasPrefix(Self.trusted),
              let global = Data(base64Encoded: lines[3]), global.count == 64,
              signed[2..<10] == key[2..<10]
        else { throw UpdateError.badSignature }
        switch signed.prefix(2) {
        case Data("ED".utf8): prehashed = true   // of the file's BLAKE2b-512
        case Data("Ed".utf8): prehashed = false  // of the file itself
        default: throw UpdateError.badSignature
        }
        self.key = try Curve25519.Signing.PublicKey(rawRepresentation: key.suffix(32))
        self.signature = signed.suffix(64)
        comment = String(lines[2].dropFirst(Self.trusted.count))
        guard self.key.isValidSignature(global, for: self.signature + Data(comment.utf8)) else {
            throw UpdateError.badSignature
        }
    }

    func verify(_ file: URL) throws {
        let message: Data
        if prehashed {
            let fd = open(file.path, O_RDONLY)
            guard fd >= 0 else { throw UpdateError.system(errno) }
            defer { close(fd) }
            message = try blake2b512 {
                let n = read(fd, $0.baseAddress, $0.count)
                guard n >= 0 else { throw UpdateError.system(errno) }
                return n
            }
        } else {
            message = try Data(contentsOf: file, options: .alwaysMapped)
        }
        guard key.isValidSignature(signature, for: message) else { throw UpdateError.badSignature }
    }

    private static let trusted = "trusted comment: "

    private static func lines(_ base64: String) -> [String]? {
        Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { String(data: $0, encoding: .utf8) }?
            .split(whereSeparator: \.isNewline).map(String.init)
    }
}
