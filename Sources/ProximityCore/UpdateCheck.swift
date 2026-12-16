import Foundation

/// The parts of the update check that do not need the network: reading GitHub's answer,
/// comparing versions and reading the checksum file. Platform independent and tested.
public enum UpdateCheck {
    public static let repository = "reuteras/MacBook-lock"

    /// The newest release that is neither a draft nor a prerelease.
    public static let latestReleaseEndpoint = "https://api.github.com/repos/\(repository)/releases/latest"

    public static let releasesPage = "https://github.com/\(repository)/releases"

    /// A version like `0.3.0` or `v0.4.0-beta.1`, compared as in Semantic Versioning.
    public struct Version: Comparable, CustomStringConvertible, Sendable {
        public let major: Int
        public let minor: Int
        public let patch: Int
        /// The part after the hyphen, split at dots. Empty for a normal release.
        public let prerelease: [String]

        public init?(_ text: String) {
            var text = Substring(text.trimmingCharacters(in: .whitespaces))
            if text.first == "v" || text.first == "V" { text = text.dropFirst() }
            if let plus = text.firstIndex(of: "+") { text = text[..<plus] }
            let parts = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let numbers = parts[0].split(separator: ".", omittingEmptySubsequences: false)
            guard numbers.count == 3 else { return nil }
            let values = numbers.compactMap { part -> Int? in
                guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
                return Int(part)
            }
            guard values.count == 3 else { return nil }
            var prerelease: [String] = []
            if parts.count == 2 {
                prerelease = parts[1].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
                let allowed = { (char: Character) in char.isASCII && (char.isLetter || char.isNumber || char == "-") }
                guard prerelease.allSatisfy({ !$0.isEmpty && $0.allSatisfy(allowed) }) else { return nil }
            }
            major = values[0]
            minor = values[1]
            patch = values[2]
            self.prerelease = prerelease
        }

        public var isPrerelease: Bool { !prerelease.isEmpty }

        public var description: String {
            let base = "\(major).\(minor).\(patch)"
            return prerelease.isEmpty ? base : base + "-" + prerelease.joined(separator: ".")
        }

        public static func < (lhs: Version, rhs: Version) -> Bool {
            let left = [lhs.major, lhs.minor, lhs.patch]
            let right = [rhs.major, rhs.minor, rhs.patch]
            if left != right { return left.lexicographicallyPrecedes(right) }
            // 1.0.0-beta < 1.0.0
            if lhs.prerelease.isEmpty || rhs.prerelease.isEmpty {
                return !lhs.prerelease.isEmpty && rhs.prerelease.isEmpty
            }
            for (leftPart, rightPart) in zip(lhs.prerelease, rhs.prerelease) where leftPart != rightPart {
                switch (Int(leftPart), Int(rightPart)) {
                case let (leftNumber?, rightNumber?): return leftNumber < rightNumber
                case (.some, .none): return true
                case (.none, .some): return false
                case (.none, .none): return leftPart < rightPart
                }
            }
            return lhs.prerelease.count < rhs.prerelease.count
        }
    }

    /// A release that can be installed.
    public struct Release: Equatable, Sendable {
        public let version: Version
        public let tag: String
        public let name: String
        /// The release notes, in Markdown.
        public let notes: String
        public let pageURL: URL
        public let zipName: String
        public let zipURL: URL
        public let checksumURL: URL
    }

    public enum CheckError: Error, Equatable, CustomStringConvertible {
        case unreadableAnswer
        case notARelease(String)
        case missingAsset(String)
        case untrustedURL(String)

        public var description: String {
            switch self {
            case .unreadableAnswer: return "GitHub's answer could not be read"
            case .notARelease(let reason): return reason
            case .missingAsset(let name): return "The release has no \(name)"
            case .untrustedURL(let url): return "Unexpected download address \(url)"
            }
        }
    }

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let name: String?
        let body: String?
        let htmlURL: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name, body, draft, prerelease, assets
            case htmlURL = "html_url"
        }
    }

    /// The name the release workflow gives the app's ZIP file.
    public static func zipName(for version: Version) -> String { "MacBook-Lock-\(version).zip" }

    /// Reads the answer from `latestReleaseEndpoint`. Only accepts downloads from this
    /// repository on github.com over HTTPS.
    public static func release(fromJSON data: Data) throws -> Release {
        guard let answer = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
            throw CheckError.unreadableAnswer
        }
        guard !answer.draft, !answer.prerelease else {
            throw CheckError.notARelease("\(answer.tagName) is a draft or prerelease")
        }
        guard let version = Version(answer.tagName), !version.isPrerelease else {
            throw CheckError.notARelease("\(answer.tagName) is not a version number")
        }
        let zipName = zipName(for: version)
        let checksumName = zipName + ".sha256"
        let zipURL = try downloadURL(named: zipName, in: answer.assets)
        let checksumURL = try downloadURL(named: checksumName, in: answer.assets)
        let pageURL = trustedURL(answer.htmlURL, pathPrefix: "/\(repository)/releases/")
            ?? URL(string: releasesPage)
        guard let pageURL else { throw CheckError.untrustedURL(answer.htmlURL) }
        return Release(
            version: version,
            tag: answer.tagName,
            name: answer.name ?? "MacBook Lock \(version)",
            notes: answer.body ?? "",
            pageURL: pageURL,
            zipName: zipName,
            zipURL: zipURL,
            checksumURL: checksumURL
        )
    }

    private static func downloadURL(named name: String, in assets: [GitHubRelease.Asset]) throws -> URL {
        guard let asset = assets.first(where: { $0.name == name }) else { throw CheckError.missingAsset(name) }
        guard let url = trustedURL(asset.browserDownloadURL, pathPrefix: "/\(repository)/releases/download/") else {
            throw CheckError.untrustedURL(asset.browserDownloadURL)
        }
        return url
    }

    private static func trustedURL(_ text: String, pathPrefix: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https", url.host == "github.com",
              url.path.hasPrefix(pathPrefix), !url.path.contains("..") else { return nil }
        return url
    }

    /// Reads a `shasum -a 256` line (`<64 hex digits>  <file name>`). Returns the digest in
    /// lowercase, or nil if the file is malformed or names another file.
    public static func checksum(fromFile text: String, fileName: String) -> String? {
        guard let line = text.split(whereSeparator: \.isNewline).first else { return nil }
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard let digest = fields.first?.lowercased(), digest.count == 64,
              digest.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        if fields.count > 1 {
            // shasum marks binary mode with a leading "*".
            var name = fields[1...].joined(separator: " ")
            if name.hasPrefix("*") { name.removeFirst() }
            guard name == fileName else { return nil }
        }
        return digest
    }

    /// Whether `release` should be offered to someone running `current`.
    public static func isNewer(_ release: Release, than current: String) -> Bool {
        guard let current = Version(current) else { return true }
        return release.version > current
    }
}
