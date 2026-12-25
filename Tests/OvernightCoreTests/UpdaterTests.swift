import CryptoKit
import XCTest
@testable import OvernightCore

final class UpdaterTests: XCTestCase {
    private var dir: URL!
    private let files = FileManager.default

    override func setUpWithError() throws {
        // Resolved, because the updater resolves /var to /private/var.
        dir = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("updater-\(UUID().uuidString)")
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try files.removeItem(at: dir)
    }

    // MARK: - BLAKE2b

    private func hash(_ bytes: [UInt8], chunk: Int = .max) -> String {
        var rest = bytes[...]
        return blake2b512 { buffer in
            let part = rest.prefix(min(chunk, buffer.count))
            buffer.copyBytes(from: part)
            rest = rest.dropFirst(part.count)
            return part.count
        }.map { String(format: "%02x", $0) }.joined()
    }

    func testBlake2b() {
        // RFC 7693, appendix A.
        XCTAssertEqual(hash(Array("abc".utf8)), "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923")
        // From Python's hashlib, around the block and buffer sizes.
        for (length, expected) in [
            0: "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce",
            127: "b6292669ccd38d5f01caae96ba272c76a879a45743afa0725d83b9ebb26665b731f1848c52f11972b6644f554c064fa90780dbbbf3a89d4fc31f67df3e5857ef",
            128: "2319e3789c47e2daa5fe807f61bec2a1a6537fa03f19ff32e87eecbfd64b7e0e8ccff439ac333b040f19b0c4ddd11a61e24ac1fe0f10a039806c5dcc0da3d115",
            129: "f59711d44a031d5f97a9413c065d1e614c417ede998590325f49bad2fd444d3e4418be19aec4e11449ac1a57207898bc57d76a1bcf3566292c20c683a5c4648f",
            200_000: "a6575becf49aff242207c8e06a76f5c117f0981869cee0a903300ab5453fe6dbf6afb3b79f1a6b70441ce4ad9c4333cbb2039c1409a0a6d556ba5c9522809b75",
        ] {
            let bytes = (0..<length).map { UInt8($0 % 251) }
            XCTAssertEqual(hash(bytes), expected, "\(length) bytes")
            XCTAssertEqual(hash(bytes, chunk: 97), expected, "\(length) bytes, 97 at a time")
        }
    }

    // MARK: - Signatures

    /// Signs the way `tauri signer sign` does.
    private struct Signer {
        let key = Curve25519.Signing.PrivateKey()
        var id = Data([1, 2, 3, 4, 5, 6, 7, 8])

        var publicKey: String {
            let line = (Data("Ed".utf8) + id + key.publicKey.rawRepresentation).base64EncodedString()
            return Data("untrusted comment: minisign public key\n\(line)\n".utf8).base64EncodedString()
        }

        func sign(_ file: Data, comment: String = "timestamp:1\tfile:Overnight.app.tar.gz\tversion:1.1.0",
                  claiming: String? = nil, prehashed: Bool = true) throws -> String {
            var rest = file[...]
            let message = !prehashed ? file : blake2b512 { buffer in
                let part = rest.prefix(buffer.count)
                buffer.copyBytes(from: part)
                rest = rest.dropFirst(part.count)
                return part.count
            }
            let signature = try key.signature(for: message)
            let global = try key.signature(for: signature + Data(comment.utf8))
            let line = (Data((prehashed ? "ED" : "Ed").utf8) + id + signature).base64EncodedString()
            return Data("untrusted comment: x\n\(line)\ntrusted comment: \(claiming ?? comment)\n\(global.base64EncodedString())\n".utf8).base64EncodedString()
        }
    }

    func testSignatures() throws {
        let signer = Signer()
        let good = Data("the app".utf8)
        let file = dir.appendingPathComponent("file"), tampered = dir.appendingPathComponent("tampered")
        try good.write(to: file)
        try Data("the apq".utf8).write(to: tampered)

        for prehashed in [true, false] {
            let signature = try Minisign(signer.sign(good, prehashed: prehashed), publicKey: signer.publicKey)
            XCTAssertNoThrow(try signature.verify(file))
            assertThrows(.badSignature) { try signature.verify(tampered) }
        }
        assertThrows(.badSignature) {
            _ = try Minisign(signer.sign(good, comment: "version:1.0.0", claiming: "version:9.0.0"), publicKey: signer.publicKey)
        }
        // Another key, with its own ID and with ours.
        assertThrows(.badSignature) { _ = try Minisign(Signer(id: Data(count: 8)).sign(good), publicKey: signer.publicKey) }
        assertThrows(.badSignature) { _ = try Minisign(Signer().sign(good), publicKey: signer.publicKey) }
        for junk in ["", "!", "aGVsbG8=", signer.publicKey] {
            assertThrows(.badSignature) { _ = try Minisign(junk, publicKey: signer.publicKey) }
        }
    }

    /// v0.1.12's signature as published: checks the key in the app.
    func testRealSignature() throws {
        let signature = try Minisign("dW50cnVzdGVkIGNvbW1lbnQ6IHNpZ25hdHVyZSBmcm9tIHRhdXJpIHNlY3JldCBrZXkKUlVSRitIWlRmaHQvUDRFMDdZSS95TnVyaktDLzBuTDNBL1NCREppN2Q4Mzdxc2drN1BGSHhMcmtiRHA4SGJRSzlYNHZubUlTK0thM2o0L1NiU2R6SmVoUkNPN3dtaldVU2djPQp0cnVzdGVkIGNvbW1lbnQ6IHRpbWVzdGFtcDoxNzk2OTY4OTEyCWZpbGU6T3Zlcm5pZ2h0LmFwcC50YXIuZ3oJdmVyc2lvbjowLjEuMTIKYU44a2wyUmNlaWhuaHROOVUyWlk1Sk5qTVpjMEdrNUpOSmlBSFJpY0pHeldnYS9MMjFHOGRSVDRNdVhLWDgxMmVKblM5cnFwNEYyam92RXc2Y01ZQWc9PQo=", publicKey: Updater.publicKey)
        XCTAssertEqual(signature.comment, "timestamp:1796968912\tfile:Overnight.app.tar.gz\tversion:0.1.12")
    }

    // MARK: - The feed

    func testIsNewer() {
        for (a, b) in [("0.1.13", "0.1.12"), ("0.2.0", "0.1.99"), ("1.0.0", "0.99.99"), ("0.1.10", "0.1.9")] {
            XCTAssertTrue(Updater.isNewer(a, than: b), "\(a) > \(b)")
            XCTAssertFalse(Updater.isNewer(b, than: a), "\(b) < \(a)")
        }
        XCTAssertFalse(Updater.isNewer("0.1.12", than: "0.1.12"))
        for junk in ["", "1", "1.2", "1.2.3.4", "1.2.x", "1..3", "-1.2.3", "2.0.0-beta"] {
            XCTAssertFalse(Updater.isNewer(junk, than: "0.0.1"), junk)
            XCTAssertFalse(Updater.isNewer("9.9.9", than: junk), junk)
        }
    }

    func testFeed() throws {
        func feed(_ version: String, _ url: String) -> Data {
            let build = #"{"url": "\#(url)", "signature": "s"}"#
            return Data(#"{"version": "\#(version)", "notes": "n", "platforms": {"darwin-aarch64": \#(build), "darwin-x86_64": \#(build)}}"#.utf8)
        }
        XCTAssertEqual(try Updater.parse(feed("1.2.3", "https://x.test/a")),
                       Release(version: "1.2.3", url: URL(string: "https://x.test/a")!, signature: "s", notes: "n"))
        for bad in [feed("1.2.3", "http://x.test/a"), feed("1.2.3", "file:///etc/passwd"), feed("new", "https://x.test/a"), Data("<html>".utf8), Data("{}".utf8)] {
            assertThrows(.badFeed) { _ = try Updater.parse(bad) }
        }
    }

    // MARK: - Installing

    /// A signed app that is never run.
    private func makeApp(_ version: String, in folder: String, id: String = Updater.bundleID, minimum: String = "12.0") throws -> URL {
        let app = dir.appendingPathComponent("\(folder)/Overnight.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try files.createDirectory(at: macOS, withIntermediateDirectories: true)
        try files.copyItem(atPath: "/usr/bin/true", toPath: macOS.appendingPathComponent("overnight").path)
        let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "overnight", "CFBundlePackageType": "APPL",
                    "CFBundleShortVersionString": version, "LSMinimumSystemVersion": minimum]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try sh("codesign --force --sign - \"$1\" 2>&1", app.path)
        return app
    }

    private func sh(_ script: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-ec", script, "sh"] + arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, script)
    }

    private func version(_ app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    /// Updates a 1.0.0 to `app`, packed by `tar` in the app's folder, and
    /// expects `error`, or the new version when nil.
    private func update(to app: URL, tar: String = "tar -czf \"$1\" Overnight.app", release: String = "1.1.0", comment: String = "version:1.1.0",
                        tamper: Bool = false, mayInstall: Bool = true, expecting error: UpdateError?, line: UInt = #line) throws {
        let installed = try makeApp("1.0.0", in: "installed-\(UUID().uuidString)")
        let archive = dir.appendingPathComponent("\(UUID().uuidString).tar.gz")
        try sh("cd \"$2\"; \(tar)", archive.path, app.deletingLastPathComponent().path)
        let signer = Signer()
        let signature = try signer.sign(Data(contentsOf: archive), comment: comment)
        var work: URL?
        let attempt = {
            try Updater.replace(installed, with: Release(version: release, url: archive, signature: signature, notes: ""), publicKey: signer.publicKey, download: {
                work = $1.deletingLastPathComponent()
                try self.files.copyItem(at: $0, to: $1)
                if tamper { try self.sh("printf x >>\"$1\"", $1.path) }
            }, mayInstall: { mayInstall })
        }
        if let error { assertThrows(error, line: line, attempt) } else { XCTAssertNoThrow(try attempt(), line: line) }
        XCTAssertEqual(version(installed), error == nil ? release : "1.0.0", line: line)
        try sh("codesign --verify --strict \"$1\"", installed.path)
        if let work { XCTAssertFalse(files.fileExists(atPath: work.path), "left \(work.path)", line: line) }
    }

    func testInstalls() throws {
        try update(to: makeApp("1.1.0", in: "new"), expecting: nil)
    }

    func testRefuses() throws {
        let new = try makeApp("1.1.0", in: "new")
        try update(to: new, tamper: true, expecting: .badSignature)
        try update(to: new, mayInstall: false, expecting: .busy)
        try update(to: new, release: "1.0.0", expecting: .notNewer)
        // An old release announced as a new one, with and without a signed version.
        try update(to: new, release: "1.2.0", expecting: .badSignature)
        try update(to: new, release: "1.2.0", comment: "timestamp:1", expecting: .badArchive("it holds another version"))
        try update(to: makeApp("1.1.0", in: "other", id: "com.example"), expecting: .badArchive("it holds another app"))
        try update(to: makeApp("1.1.0", in: "future", minimum: "99.0"), expecting: .needsMacOS("99.0"))
    }

    func testRefusesOtherLayouts() throws {
        let new = try makeApp("1.1.0", in: "new")
        let layout = UpdateError.badArchive("it doesn't hold just Overnight.app")
        try update(to: new, tar: "tar -czf \"$1\" -C Overnight.app Contents", expecting: layout)
        try update(to: new, tar: "echo >extra; tar -czf \"$1\" Overnight.app extra; rm extra", expecting: layout)
        try update(to: new, tar: "mkdir l; ln -s /Applications l/Overnight.app; tar -czf \"$1\" -C l Overnight.app", expecting: layout)
    }

    func testRefusesBrokenSeal() throws {
        let new = try makeApp("1.1.0", in: "new")
        try Data("x".utf8).write(to: new.appendingPathComponent("Contents/extra"))
        let archive = dir.appendingPathComponent("a.tar.gz")
        try sh("cd \"$2\"; tar -czf \"$1\" Overnight.app", archive.path, new.deletingLastPathComponent().path)
        XCTAssertThrowsError(try Updater.unpack(archive, in: dir.appendingPathComponent("out"), version: "1.1.0")) {
            guard case UpdateError.badArchive(let why) = $0 else { return XCTFail("\($0)") }
            XCTAssertTrue(why.contains("Overnight.app"), why)
        }
    }

    func testRefusesPlacesItCannotReplace() throws {
        let release = Release(version: "1.1.0", url: dir, signature: "", notes: "")
        func attempt(_ app: URL) throws {
            try Updater.replace(app, with: release, download: { _, _ in XCTFail("downloaded") }, mayInstall: { true })
        }
        assertThrows(.notAnApp) { try attempt(self.dir) }
        let translocated = try makeApp("1.0.0", in: "AppTranslocation/X/d")
        assertThrows(.translocated) { try attempt(translocated) }
        let locked = try makeApp("1.0.0", in: "locked"), folder = locked.deletingLastPathComponent().path
        chmod(folder, 0o555)
        defer { chmod(folder, 0o755) }
        assertThrows(.notWritable(folder)) { try attempt(locked) }
    }

    func testSwapWithoutAtomicRename() throws {
        let old = try makeApp("1.0.0", in: "old"), new = try makeApp("1.1.0", in: "new")
        let backup = dir.appendingPathComponent("backup.app")
        // The new app is missing: the old one goes back.
        assertThrows(.system(ENOENT)) { try Updater.swap(self.dir.appendingPathComponent("gone"), old, backup: backup, atomically: false) }
        XCTAssertEqual(version(old), "1.0.0")
        try Updater.swap(new, old, backup: backup, atomically: false)
        XCTAssertEqual(version(old), "1.1.0")
        XCTAssertEqual(version(backup), "1.0.0")
    }

    // MARK: - Real releases, on request

    /// The release workflow points OVERNIGHT_TEST_RELEASE at the folder with
    /// the latest.json and archive it's about to publish, and this installs
    /// them as the app would: a wrong key can't ship.
    func testReleaseInFolder() throws {
        guard let folder = ProcessInfo.processInfo.environment["OVERNIGHT_TEST_RELEASE"].map(URL.init(fileURLWithPath:)) else { throw XCTSkip("OVERNIGHT_TEST_RELEASE isn't set") }
        let release = try Updater.parse(Data(contentsOf: folder.appendingPathComponent("latest.json")))
        let installed = try makeApp("0.0.1", in: "installed")
        try Updater.replace(installed, with: release, download: { url, file in
            try self.files.copyItem(at: folder.appendingPathComponent(url.lastPathComponent), to: file)
        }, mayInstall: { true })
        XCTAssertEqual(version(installed), release.version)
    }

    /// Updates a stand-in from GitHub's latest release, for OVERNIGHT_TEST_NETWORK=1.
    func testLatestReleaseFromGitHub() throws {
        guard ProcessInfo.processInfo.environment["OVERNIGHT_TEST_NETWORK"] != nil else { throw XCTSkip("OVERNIGHT_TEST_NETWORK isn't set") }
        let installed = try makeApp("0.0.1", in: "installed")
        let done = expectation(description: "installed"), upToDate = expectation(description: "up to date")
        Updater.check(current: "0.0.1") { found in
            XCTAssertTrue(Thread.isMainThread)
            guard case .success(let release?) = found else { XCTFail("\(found)"); return done.fulfill() }
            Updater.check(current: release.version) { found in
                if case .success(nil) = found {} else { XCTFail("\(found)") }
                upToDate.fulfill()
            }
            Updater.install(release, bundle: installed, mayInstall: { Thread.isMainThread }) { result in
                if case .failure(let error) = result { XCTFail("\(error)") }
                XCTAssertEqual(self.version(installed), release.version)
                done.fulfill()
            }
        }
        wait(for: [done, upToDate], timeout: 120)
    }

    private func assertThrows(_ expected: UpdateError, line: UInt = #line, _ work: () throws -> Void) {
        XCTAssertThrowsError(try work(), line: line) { XCTAssertEqual($0 as? UpdateError, expected, line: line) }
    }
}
