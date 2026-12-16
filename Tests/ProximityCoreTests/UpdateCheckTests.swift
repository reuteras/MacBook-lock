import Foundation
@testable import ProximityCore
import XCTest

final class UpdateCheckTests: XCTestCase {
    private typealias Version = UpdateCheck.Version

    private func version(_ text: String) throws -> Version {
        try XCTUnwrap(Version(text), "could not parse \(text)")
    }

    // MARK: - Versions

    func testParsesVersions() throws {
        let plain = try version("0.3.0")
        XCTAssertEqual([plain.major, plain.minor, plain.patch], [0, 3, 0])
        XCTAssertFalse(plain.isPrerelease)
        XCTAssertEqual(try version("v1.2.3").description, "1.2.3")
        XCTAssertEqual(try version("1.2.3-beta.1").prerelease, ["beta", "1"])
        XCTAssertEqual(try version("1.2.3+build.5").description, "1.2.3")
    }

    func testRejectsMalformedVersions() {
        for text in ["", "1", "1.2", "1.2.3.4", "1.x.3", "1..3", "1.2.3-", "1.2.3-beta..1", "dev", "-1.2.3"] {
            XCTAssertNil(Version(text), text)
        }
    }

    func testOrdersVersions() throws {
        let ordered = [
            "0.2.0", "0.3.0", "0.10.0", "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta",
            "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0", "1.0.1", "2.0.0"
        ]
        let versions = try ordered.map(version)
        for (lower, higher) in zip(versions, versions.dropFirst()) {
            XCTAssertLessThan(lower, higher)
            XCTAssertFalse(higher < lower)
        }
        XCTAssertEqual(try version("v1.0.0"), try version("1.0.0"))
    }

    // MARK: - GitHub's answer

    private func answer(
        tag: String = "v0.4.0",
        draft: Bool = false,
        prerelease: Bool = false,
        assets: [(String, String)]? = nil
    ) throws -> Data {
        let base = "https://github.com/reuteras/MacBook-lock/releases/download/\(tag)/"
        let assetList = assets ?? [
            ("MacBook-Lock-0.4.0.zip", base + "MacBook-Lock-0.4.0.zip"),
            ("MacBook-Lock-0.4.0.zip.sha256", base + "MacBook-Lock-0.4.0.zip.sha256")
        ]
        let json: [String: Any] = [
            "tag_name": tag,
            "name": "MacBook Lock 0.4.0",
            "body": "Notes",
            "html_url": "https://github.com/reuteras/MacBook-lock/releases/tag/\(tag)",
            "draft": draft,
            "prerelease": prerelease,
            "assets": assetList.map { ["name": $0.0, "browser_download_url": $0.1, "size": 1] }
        ]
        return try JSONSerialization.data(withJSONObject: json)
    }

    func testReadsRelease() throws {
        let release = try UpdateCheck.release(fromJSON: answer())
        XCTAssertEqual(release.version, try version("0.4.0"))
        XCTAssertEqual(release.tag, "v0.4.0")
        XCTAssertEqual(release.name, "MacBook Lock 0.4.0")
        XCTAssertEqual(release.notes, "Notes")
        XCTAssertEqual(release.zipName, "MacBook-Lock-0.4.0.zip")
        XCTAssertEqual(release.zipURL.lastPathComponent, "MacBook-Lock-0.4.0.zip")
        XCTAssertEqual(release.checksumURL.lastPathComponent, "MacBook-Lock-0.4.0.zip.sha256")
        XCTAssertEqual(release.pageURL.absoluteString, "https://github.com/reuteras/MacBook-lock/releases/tag/v0.4.0")
    }

    func testRejectsDraftsAndPrereleases() throws {
        XCTAssertThrowsError(try UpdateCheck.release(fromJSON: answer(draft: true)))
        XCTAssertThrowsError(try UpdateCheck.release(fromJSON: answer(prerelease: true)))
        XCTAssertThrowsError(try UpdateCheck.release(fromJSON: answer(tag: "v0.4.0-beta.1")))
        XCTAssertThrowsError(try UpdateCheck.release(fromJSON: answer(tag: "latest")))
    }

    func testRejectsGarbage() {
        XCTAssertThrowsError(try UpdateCheck.release(fromJSON: Data("not json".utf8))) { error in
            XCTAssertEqual(error as? UpdateCheck.CheckError, .unreadableAnswer)
        }
    }

    func testRequiresBothAssets() throws {
        let base = "https://github.com/reuteras/MacBook-lock/releases/download/v0.4.0/"
        let onlyZip = try answer(assets: [("MacBook-Lock-0.4.0.zip", base + "MacBook-Lock-0.4.0.zip")])
        XCTAssertThrowsError(try UpdateCheck.release(fromJSON: onlyZip)) { error in
            XCTAssertEqual(error as? UpdateCheck.CheckError, .missingAsset("MacBook-Lock-0.4.0.zip.sha256"))
        }
    }

    func testRejectsDownloadsFromElsewhere() throws {
        let good = "https://github.com/reuteras/MacBook-lock/releases/download/v0.4.0/MacBook-Lock-0.4.0.zip.sha256"
        for bad in [
            "http://github.com/reuteras/MacBook-lock/releases/download/v0.4.0/MacBook-Lock-0.4.0.zip",
            "https://example.com/reuteras/MacBook-lock/releases/download/v0.4.0/MacBook-Lock-0.4.0.zip",
            "https://github.com/someone-else/MacBook-lock/releases/download/v0.4.0/MacBook-Lock-0.4.0.zip",
            "https://github.com/reuteras/MacBook-lock/releases/download/../../x/MacBook-Lock-0.4.0.zip"
        ] {
            let data = try answer(assets: [
                ("MacBook-Lock-0.4.0.zip", bad),
                ("MacBook-Lock-0.4.0.zip.sha256", good)
            ])
            XCTAssertThrowsError(try UpdateCheck.release(fromJSON: data), bad)
        }
    }

    func testIsNewer() throws {
        let release = try UpdateCheck.release(fromJSON: answer())
        XCTAssertTrue(UpdateCheck.isNewer(release, than: "0.3.0"))
        XCTAssertTrue(UpdateCheck.isNewer(release, than: "0.4.0-beta.1"))
        XCTAssertFalse(UpdateCheck.isNewer(release, than: "0.4.0"))
        XCTAssertFalse(UpdateCheck.isNewer(release, than: "0.10.0"))
        XCTAssertTrue(UpdateCheck.isNewer(release, than: "dev"))
    }

    // MARK: - Checksum file

    func testReadsChecksumFile() {
        let digest = String(repeating: "aB", count: 32)
        let name = "MacBook-Lock-0.4.0.zip"
        XCTAssertEqual(UpdateCheck.checksum(fromFile: "\(digest)  \(name)\n", fileName: name), digest.lowercased())
        XCTAssertEqual(UpdateCheck.checksum(fromFile: "\(digest) *\(name)\n", fileName: name), digest.lowercased())
        XCTAssertEqual(UpdateCheck.checksum(fromFile: digest, fileName: name), digest.lowercased())
        XCTAssertNil(UpdateCheck.checksum(fromFile: "\(digest)  other.zip", fileName: name))
        XCTAssertNil(UpdateCheck.checksum(fromFile: "abc  \(name)", fileName: name))
        XCTAssertNil(UpdateCheck.checksum(fromFile: String(repeating: "g", count: 64), fileName: name))
        XCTAssertNil(UpdateCheck.checksum(fromFile: "", fileName: name))
    }
}
