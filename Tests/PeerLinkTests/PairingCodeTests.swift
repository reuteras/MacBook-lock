import Foundation
import XCTest
@testable import PeerLink

final class PairingCodeTests: XCTestCase {
    private let code = PairingCode(senderID: UUID(), key: PeerFrame.randomBytes(32))

    func testCRC16CheckValue() {
        XCTAssertEqual(PairingCode.crc16(Array("123456789".utf8)), 0x29B1)
    }

    func testBase32RFC4648Vectors() {
        // RFC 4648 section 10 test vectors.
        let cases = [
            "": "", "f": "MY", "fo": "MZXQ", "foo": "MZXW6", "foob": "MZXW6YQ", // codespell:ignore fo
            "fooba": "MZXW6YTB", "foobar": "MZXW6YTBOI"
        ]
        for (plain, encoded) in cases {
            XCTAssertEqual(Base32.encode(Array(plain.utf8)), encoded)
            XCTAssertEqual(Base32.decode(encoded), Array(plain.utf8))
        }
        XCTAssertNil(Base32.decode("MZXW1"))
        // Non-zero trailing bits are not a canonical encoding.
        XCTAssertNil(Base32.decode("MZ"))
    }

    func testShape() {
        let string = code.string
        XCTAssertTrue(string.hasPrefix("mbl1:"))
        let groups = string.dropFirst(5).split(separator: "-")
        XCTAssertEqual(groups.count, 20)
        XCTAssertTrue(groups.allSatisfy { $0.count == 4 })
        XCTAssertEqual(string.count, 5 + 80 + 19)
    }

    func testRoundTripIgnoresCaseSpacesAndDashes() throws {
        XCTAssertEqual(try PairingCode(parsing: code.string), code)
        let messy = "  " + code.string.lowercased().replacingOccurrences(of: "-", with: " \n") + "\n"
        XCTAssertEqual(try PairingCode(parsing: messy), code)
        XCTAssertEqual(try PairingCode(parsing: "MBL1:" + code.string.dropFirst(5)), code)
    }

    func testTypoIsCaught() {
        var characters = Array(code.string)
        let index = 10
        characters[index] = characters[index] == "A" ? "B" : "A"
        XCTAssertThrowsError(try PairingCode(parsing: String(characters))) {
            XCTAssertEqual($0 as? PairingCode.DecodeError, .checksumMismatch)
        }
    }

    func testErrors() {
        XCTAssertThrowsError(try PairingCode(parsing: "ABCD-EFGH")) {
            XCTAssertEqual($0 as? PairingCode.DecodeError, .missingPrefix)
        }
        XCTAssertThrowsError(try PairingCode(parsing: "mbl1:" + String(repeating: "A", count: 79) + "0")) {
            XCTAssertEqual($0 as? PairingCode.DecodeError, .badCharacter)
        }
        XCTAssertThrowsError(try PairingCode(parsing: String(code.string.dropLast(4)))) {
            XCTAssertEqual($0 as? PairingCode.DecodeError, .badLength)
        }
    }
}
