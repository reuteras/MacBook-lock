import Foundation
@testable import ProximityCore
import XCTest

final class PushoverTests: XCTestCase {
    private let token = "appTokenForTests0000000000000A"
    private let user = "userKeyForTests00000000000000B"

    private func fields(_ body: Data) -> [String: String] {
        let text = String(bytes: body, encoding: .utf8) ?? ""
        var result: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            XCTAssertEqual(parts.count, 2, "malformed pair \(pair)")
            result[parts[0]] = parts[1].removingPercentEncoding
        }
        return result
    }

    func testBodyHasAllFields() {
        let date = Date(timeIntervalSince1970: 1_765_000_000)
        let message = Pushover.Message(title: "MacBook locked", text: "Device moved away", priority: .high, date: date)
        let decoded = fields(Pushover.formBody(token: token, user: user, message: message))
        XCTAssertEqual(decoded, [
            "token": token,
            "user": user,
            "title": "MacBook locked",
            "message": "Device moved away",
            "priority": "1",
            "timestamp": "1765000000"
        ])
    }

    func testValidationBodyHasOnlyKeys() {
        XCTAssertEqual(fields(Pushover.validationBody(token: token, user: user)), ["token": token, "user": user])
    }

    func testValidationAnswers() {
        let valid = Data(#"{"status":1,"group":0,"devices":["iphone"],"request":"x"}"#.utf8)
        XCTAssertEqual(Pushover.outcome(statusCode: 200, body: valid), .sent)
        let invalid = Data(#"{"user":"invalid","errors":["user key is invalid"],"status":0,"request":"x"}"#.utf8)
        XCTAssertEqual(Pushover.outcome(statusCode: 400, body: invalid), .rejected("user key is invalid"))
    }

    func testBodyWithoutDateHasNoTimestamp() {
        let message = Pushover.Message(title: "T", text: "M")
        let decoded = fields(Pushover.formBody(token: token, user: user, message: message))
        XCTAssertNil(decoded["timestamp"])
        XCTAssertEqual(decoded["priority"], "0")
    }

    func testSpecialCharactersAreEncoded() {
        let text = "a&b=c +d (−80 dBm) 100% ✓"
        let body = Pushover.formBody(token: token, user: user, message: .init(title: "x", text: text))
        let raw = String(bytes: body, encoding: .utf8) ?? ""
        XCTAssertEqual(raw.components(separatedBy: "&").count, 5, "an & in the text must not split a field")
        XCTAssertFalse(raw.contains(" "))
        XCTAssertFalse(raw.contains("+"), "a + would be read as a space")
        XCTAssertEqual(fields(body)["message"], text)
    }

    func testKeyValidation() {
        XCTAssertTrue(Pushover.isValidKey(token))
        XCTAssertFalse(Pushover.isValidKey(""))
        XCTAssertFalse(Pushover.isValidKey(String(token.dropLast())))
        XCTAssertFalse(Pushover.isValidKey(token + "a"))
        XCTAssertFalse(Pushover.isValidKey(" " + token.dropFirst()))
        XCTAssertFalse(Pushover.isValidKey("appTokenForTests0000000000000Ü"))
    }

    func testSuccess() {
        let body = Data(#"{"status":1,"request":"647d2300-702c-4b38-8b2f-d56326ae460b"}"#.utf8)
        XCTAssertEqual(Pushover.outcome(statusCode: 200, body: body), .sent)
    }

    func testRejectedListsErrors() {
        let body = Data(#"{"user":"invalid","errors":["user identifier is invalid"],"status":0,"request":"x"}"#.utf8)
        let outcome = Pushover.outcome(statusCode: 400, body: body)
        XCTAssertEqual(outcome, .rejected("user identifier is invalid"))
        XCTAssertFalse(outcome.shouldRetry)
    }

    func testRejectedWithoutJSON() {
        XCTAssertEqual(Pushover.outcome(statusCode: 429, body: Data()), .rejected("HTTP 429"))
    }

    func testServerErrorIsRetried() {
        let outcome = Pushover.outcome(statusCode: 503, body: Data("<html>".utf8))
        XCTAssertEqual(outcome, .failed("HTTP 503"))
        XCTAssertTrue(outcome.shouldRetry)
    }

    func testStatusZeroOn200IsNotSuccess() {
        let body = Data(#"{"status":0}"#.utf8)
        XCTAssertEqual(Pushover.outcome(statusCode: 200, body: body), .failed("HTTP 200"))
    }
}
