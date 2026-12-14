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
