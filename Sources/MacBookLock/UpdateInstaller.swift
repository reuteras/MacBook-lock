import CryptoKit
import Foundation
import ProximityCore
import Security

/// Downloads, checks and installs an update.
///
/// The download is checked against the release's SHA-256 file, and the unpacked app must be a
/// valid, Apple silicon build of this app with the expected version. If this copy is signed
/// with a Developer ID, the new one must be signed by the same team; if it is not, the new one
/// must be signed by `releaseTeamID` (when set). A build signed by `releaseTeamID` must also be
/// a notarized Developer ID build of this app. A small shell
/// script then waits for the app to quit, swaps the new app in, removes the quarantine flag and
/// opens it. If anything fails before the swap, nothing changes.
enum UpdateInstaller {
    /// The Apple Developer team that signs the release builds. The release workflow refuses to
    /// publish a Developer ID build signed by any other team.
    static let releaseTeamID = "Z2QJJPYM6C"

    struct UpdateError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// Where this app is, if it can be replaced from here.
    static func installTarget() throws -> URL {
        let target = Bundle.main.bundleURL
        guard target.pathExtension == "app" else {
            throw UpdateError("MacBook Lock is not running from an app bundle.")
        }
        guard !target.path.contains("/AppTranslocation/") else {
            throw UpdateError("""
                macOS runs this copy from a temporary location. Move MacBook Lock to the \
                Applications folder, open it from there and try again.
                """)
        }
        let parent = target.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parent) else {
            throw UpdateError("No permission to replace the app in \(parent). Update it by hand (see the README).")
        }
        return target
    }

    static func fetchLatestRelease() async throws -> UpdateCheck.Release {
        guard let url = URL(string: UpdateCheck.latestReleaseEndpoint) else { throw UpdateError("Invalid address") }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacBookLock-update-check", forHTTPHeaderField: "User-Agent")
        let data = try await fetch(request, limit: Limit.releaseInfo, what: "GitHub")
        return try UpdateCheck.release(fromJSON: data)
    }

    /// Downloads the ZIP, checks its SHA-256 and unpacks it. Returns the unpacked app.
    static func download(_ release: UpdateCheck.Release, into work: URL) async throws -> URL {
        let checksumData = try await fetch(
            URLRequest(url: release.checksumURL), limit: Limit.checksum, what: "The checksum download"
        )
        guard let expected = UpdateCheck.checksum(
            fromFile: String(bytes: checksumData, encoding: .utf8) ?? "", fileName: release.zipName
        ) else { throw UpdateError("The release's checksum file could not be read.") }

        let zip = work.appendingPathComponent(release.zipName)
        _ = try await fetch(URLRequest(url: release.zipURL), limit: Limit.zip, what: "The download", to: zip)

        let digest = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe))
        let actual = digest.map { String(format: "%02x", $0) }.joined()
        guard actual == expected else {
            throw UpdateError("The download does not match its SHA-256 checksum.")
        }
        AppLog.info("Update download verified: SHA-256 \(actual)")

        let unpacked = work.appendingPathComponent("unpacked")
        try await unpack(zip, to: unpacked)
        let apps = try FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first else {
            throw UpdateError("The download does not contain exactly one app.")
        }
        return app
    }

    /// Checks that the unpacked app is what it claims to be before it replaces this one.
    static func verify(_ app: URL, release: UpdateCheck.Release) throws {
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == Bundle.main.bundleIdentifier else {
            throw UpdateError("The downloaded app is not MacBook Lock.")
        }
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String
        guard version == release.version.description else {
            throw UpdateError("The downloaded app is version \(version ?? "?"), not \(release.version).")
        }
        let archs = bundle.executableArchitectures?.map(\.intValue) ?? []
        guard archs == [NSBundleExecutableArchitectureARM64] else {
            throw UpdateError("The downloaded app is not an Apple silicon build.")
        }
        let staticCode = try staticCode(for: app)
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidity(staticCode, flags, nil)
        guard status == errSecSuccess else {
            throw UpdateError("The downloaded app's code signature is not valid (error \(status)).")
        }
        let currentTeam = teamIdentifier(of: try ownStaticCode())
        let newTeam = teamIdentifier(of: staticCode)
        if let currentTeam {
            guard newTeam == currentTeam else {
                throw UpdateError("The downloaded app is signed by \(newTeam ?? "no team"), not by \(currentTeam).")
            }
        } else if !releaseTeamID.isEmpty, newTeam != releaseTeamID {
            // An ad-hoc copy (an older release or a build from source) moves only to a release
            // build signed by our team, never to another ad-hoc build. Forks that leave
            // releaseTeamID empty keep updating between ad-hoc builds.
            throw UpdateError("The downloaded app is signed by \(newTeam ?? "no team"), not by \(releaseTeamID).")
        }
        if let newTeam, newTeam == releaseTeamID, let bundleID = Bundle.main.bundleIdentifier {
            try checkRelease(staticCode, team: newTeam, bundleID: bundleID)
        }
    }

    /// Checks that the app is a notarized Developer ID build of this app by the release team:
    /// the certificate chain ends at Apple and Apple has notarized this exact build.
    private static func checkRelease(_ code: SecStaticCode, team: String, bundleID: String) throws {
        let text = """
            anchor apple generic \
            and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
            and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
            and certificate leaf[subject.OU] = "\(team)" \
            and identifier "\(bundleID)" \
            and notarized
            """
        var requirement: SecRequirement?
        let created = SecRequirementCreateWithString(text as CFString, [], &requirement)
        guard created == errSecSuccess, let requirement else {
            throw UpdateError("The release signing requirement could not be built.")
        }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement)
        guard status == errSecSuccess else {
            throw UpdateError("""
                The downloaded app is not a notarized Developer ID build by team \(team) \
                (error \(status)).
                """)
        }
    }

    private static func staticCode(for url: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard status == errSecSuccess, let code else {
            throw UpdateError("The downloaded app's code signature could not be read (error \(status)).")
        }
        return code
    }

    private static func ownStaticCode() throws -> SecStaticCode {
        var code: SecCode?
        var staticCode: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else {
            throw UpdateError("This app's own code signature could not be read.")
        }
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
            throw UpdateError("This app's own code signature could not be read.")
        }
        return staticCode
    }

    /// This build's code hash (cdhash) in hex: what Keychain and firewall rules for an ad-hoc
    /// signed app are tied to. Nil if it cannot be read (for example an unsigned debug build).
    static func ownCodeHash() -> String? {
        var info: CFDictionary?
        guard let code = try? ownStaticCode() else { return nil }
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess else { return nil }
        guard let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
        return unique.map { String(format: "%02x", $0) }.joined()
    }

    /// The Developer ID team, or nil for an ad-hoc signature.
    private static func teamIdentifier(of code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
            == errSecSuccess, let info = info as? [String: Any] else { return nil }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Starts the script that replaces the app once this process has quit.
    static func start(newApp: URL, target: URL, work: URL, version: UpdateCheck.Version) throws {
        let script = work.appendingPathComponent("install.sh")
        try Data(installScript.utf8).write(to: script)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [
            script.path,
            String(ProcessInfo.processInfo.processIdentifier),
            newApp.path,
            target.path,
            work.path,
            AppLog.file.url.path,
            version.description
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Arguments: app PID, new app, installed app, work folder, log file, version.
    private static let installScript = #"""
        #!/bin/bash
        # Installs a downloaded and verified MacBook Lock update. Started by the app, which then quits.
        set -u
        pid="$1" new_app="$2" target="$3" work="$4" log="$5" version="$6"
        note() { printf '%s INFO  Updater: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$log"; }
        warn() { printf '%s WARN  Updater: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$log"; }

        # Wait up to 30 seconds for MacBook Lock to quit.
        for _ in $(seq 1 150); do
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.2
        done
        if kill -0 "$pid" 2>/dev/null; then
            note "MacBook Lock did not quit; update to $version not installed"
            rm -rf "$work"
            exit 1
        fi

        if ! mv "$target" "$work/previous.app"; then
            note "could not move the old version away; update to $version not installed"
            open "$target"
            rm -rf "$work"
            exit 1
        fi
        if ! mv "$new_app" "$target"; then
            note "could not move version $version into place; restoring the old version"
            if mv "$work/previous.app" "$target"; then
                open "$target"
                rm -rf "$work"
            else
                # Never delete the only copy of the app. The work folder is temporary, so
                # macOS may clean it up eventually: say where it is so it can be moved back.
                warn "could not restore the old version; move $work/previous.app to $target by hand"
            fi
            exit 1
        fi

        # The same command as in the README. Needed for ad-hoc signed builds; harmless for
        # notarized ones.
        xattr -dr com.apple.quarantine "$target"
        note "installed version $version at $target; opening it"
        open "$target" || note "could not open $target; open it by hand"
        rm -rf "$work"
        """#

    /// Unpacks with ditto, stopping it if the result grows past `Limit.unpacked` bytes or
    /// `Limit.unpackedFiles` files, or takes longer than `Limit.unpackTime`. It looks at what is
    /// written, not at the sizes the ZIP claims, which a crafted archive could get wrong.
    static func unpack(_ zip: URL, to folder: URL) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, folder.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = ContinuousClock.now + Limit.unpackTime
        while true {
            let finished = !process.isRunning
            if let problem = unpackProblem(in: folder) {
                process.terminate()
                throw UpdateError("The download unpacks to \(problem) and was stopped.")
            }
            if finished { break }
            if ContinuousClock.now > deadline {
                process.terminate()
                throw UpdateError("Unpacking the download took longer than \(Limit.unpackTime) and was stopped.")
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError("Unpacking the download failed (ditto status \(process.terminationStatus)).")
        }
    }

    /// What is wrong with the unpacked folder so far, or nil.
    private static func unpackProblem(in folder: URL) -> String? {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else {
            return nil
        }
        var bytes = 0
        var files = 0
        for case let item as URL in items {
            files += 1
            if files > Limit.unpackedFiles { return "more than \(Limit.unpackedFiles) files" }
            bytes += (try? item.resourceValues(forKeys: Set(keys)).totalFileAllocatedSize) ?? 0
            if bytes > Limit.unpacked { return "more than \(Limit.unpacked >> 20) MiB" }
        }
        return nil
    }
}

/// Size-limited downloads.
extension UpdateInstaller {
    /// Size limits, far above the real sizes (the 0.3.3 ZIP is about 0.7 MB), so a broken or
    /// hostile server cannot fill the disk or memory.
    enum Limit {
        static let releaseInfo = 1 << 20  // 1 MiB
        static let checksum = 4 << 10  // 4 KiB
        static let zip = 50 << 20  // 50 MiB
        /// The unpacked app is a few MB in a few dozen files.
        static let unpacked = 200 << 20  // 200 MiB
        static let unpackedFiles = 10_000
        static let unpackTime: Duration = .seconds(60)
    }

    /// Fetches `request` and stops as soon as the answer is larger than `limit` bytes. With
    /// `file`, the body is written there and the returned data is empty; otherwise it is returned.
    static func fetch(_ request: URLRequest, limit: Int, what: String, to file: URL? = nil) async throws -> Data {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        try checkStatus(response, what: what)
        let tooLarge = UpdateError("\(what) is larger than \(limit / 1024) KiB and was stopped.")
        if response.expectedContentLength > Int64(limit) { throw tooLarge }

        var output: FileHandle?
        if let file {
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
                throw UpdateError("Could not create \(file.lastPathComponent).")
            }
            output = try FileHandle(forWritingTo: file)
        }
        defer { try? output?.close() }

        var buffer = Data()
        var total = 0
        for try await byte in bytes {
            total += 1
            if total > limit { throw tooLarge }
            buffer.append(byte)
            if let output, buffer.count >= 1 << 16 {
                try output.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        guard let output else { return buffer }
        try output.write(contentsOf: buffer)
        return Data()
    }

    static func checkStatus(_ response: URLResponse, what: String) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw UpdateError("\(what) failed with HTTP \(code).") }
    }
}
