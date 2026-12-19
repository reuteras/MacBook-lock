import Foundation
import XCTest
@testable import ProximityCore

final class OverrideSwitchTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OverrideSwitchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testInactiveWhenNothingThere() {
        let state = OverrideSwitch(directory: directory).check()
        XCTAssertEqual(state, .inactive)
        XCTAssertFalse(state.blocksLocking)
    }

    func testActiveWithFile() throws {
        let path = directory.appendingPathComponent(OverrideSwitch.name)
        try Data().write(to: path)
        let state = OverrideSwitch(directory: directory).check()
        XCTAssertEqual(state, .active(path: path.path))
        XCTAssertTrue(state.blocksLocking)
    }

    func testActiveWithFolder() throws {
        // A folder is what you can create from the Files app on an iPhone.
        let path = directory.appendingPathComponent(OverrideSwitch.name, isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        XCTAssertTrue(OverrideSwitch(directory: directory).check().blocksLocking)
    }

    func testActiveWithICloudPlaceholder() throws {
        let path = directory.appendingPathComponent(".\(OverrideSwitch.name).icloud")
        try Data().write(to: path)
        XCTAssertEqual(OverrideSwitch(directory: directory).check(), .active(path: path.path))
    }

    func testOtherNamesDoNotCount() throws {
        try Data().write(to: directory.appendingPathComponent("MacBookLock-disable.txt"))
        try Data().write(to: directory.appendingPathComponent("macbooklock"))
        XCTAssertEqual(OverrideSwitch(directory: directory).check(), .inactive)
    }

    func testMissingDirectoryIsUnreadableAndDoesNotBlock() {
        let missing = directory.appendingPathComponent("nope", isDirectory: true)
        let state = OverrideSwitch(directory: missing).check()
        guard case .unreadable = state else {
            return XCTFail("expected unreadable, got \(state)")
        }
        XCTAssertFalse(state.blocksLocking)
    }

    func testRemovingOverrideReenablesLocking() throws {
        let path = directory.appendingPathComponent(OverrideSwitch.name)
        try Data().write(to: path)
        let override = OverrideSwitch(directory: directory)
        XCTAssertTrue(override.check().blocksLocking)
        try FileManager.default.removeItem(at: path)
        XCTAssertFalse(override.check().blocksLocking)
    }
}

final class FileLogTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileLogTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testCreatesDirectoryAndAppendsLines() throws {
        let log = FileLog(url: directory.appendingPathComponent("sub/test.log"))
        log.write("first")
        log.write("second")
        let text = try String(contentsOf: log.url, encoding: .utf8)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasSuffix(" first"))
        XCTAssertTrue(lines[1].hasSuffix(" second"))
    }

    func testLineBreaksCannotAddLines() throws {
        let log = FileLog(url: directory.appendingPathComponent("test.log"))
        // A Bluetooth device name chosen by someone nearby, trying to fake a log line.
        let fake = "2026-01-01 00:00:00.000 +00:00 EVENT Locking screen"
        log.write("Device found: x\n\(fake)\r\u{2028}\u{1B}[0m")
        let text = try String(contentsOf: log.url, encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n", omittingEmptySubsequences: false).count, 2, text)
        XCTAssertTrue(text.hasSuffix(#" Device found: x\n"# + fake + #"\r\u{2028}\u{1b}[0m"# + "\n"), text)
        XCTAssertEqual(FileLog.oneLine("tab\tstays, ÅÄÖ and emoji 🔒 stay"), "tab\tstays, ÅÄÖ and emoji 🔒 stay")
    }

    func testOnlyTheUserCanReadTheLog() throws {
        let log = FileLog(url: directory.appendingPathComponent("sub/test.log"))
        log.write("hello")
        let manager = FileManager.default
        let fileMode = try manager.attributesOfItem(atPath: log.url.path)[.posixPermissions] as? Int
        let folder = log.url.deletingLastPathComponent().path
        let folderMode = try manager.attributesOfItem(atPath: folder)[.posixPermissions] as? Int
        XCTAssertEqual(fileMode, 0o600)
        XCTAssertEqual(folderMode, 0o700)
    }

    func testTightensAnExistingLog() throws {
        let url = directory.appendingPathComponent("test.log")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("old line\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        FileLog(url: url).write("new line")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).hasPrefix("old line\n"))
    }

    func testTimestampFormat() throws {
        let log = FileLog(url: directory.appendingPathComponent("test.log"))
        log.write("hello", date: Date(timeIntervalSince1970: 0))
        let text = try String(contentsOf: log.url, encoding: .utf8)
        // Local time zone varies; check the shape.
        let pattern = #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3} (?:[+-]\d{2}:\d{2}|Z) hello\n$"#
        XCTAssertNotNil(text.range(of: pattern, options: .regularExpression), text)
    }

    func testRotatesWhenFull() throws {
        let log = FileLog(url: directory.appendingPathComponent("test.log"), maxBytes: 200)
        for index in 0..<20 { log.write("line \(index) with some padding to fill the file") }
        let current = try String(contentsOf: log.url, encoding: .utf8)
        let rotated = try String(contentsOf: log.rotatedURL, encoding: .utf8)
        XCTAssertLessThanOrEqual(current.utf8.count, 200)
        XCTAssertLessThanOrEqual(rotated.utf8.count, 200)
        XCTAssertTrue(current.contains("line 19"))
        XCTAssertFalse(rotated.contains("line 19"))
    }

    func testConcurrentWritesAreAllKept() throws {
        let log = FileLog(url: directory.appendingPathComponent("test.log"))
        DispatchQueue.concurrentPerform(iterations: 100) { index in log.write("entry \(index)") }
        let text = try String(contentsOf: log.url, encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").count, 100)
    }
}
