import XCTest
@testable import PeerLink

final class PeerHostTests: XCTestCase {
    func testNamesAndAddresses() throws {
        XCTAssertEqual(try XCTUnwrap(PeerHost("DESKTOP-1234")).text, "DESKTOP-1234.local:47820")
        XCTAssertEqual(try XCTUnwrap(PeerHost("  pc.local \n")).text, "pc.local:47820")
        XCTAssertEqual(try XCTUnwrap(PeerHost("192.168.1.20")).text, "192.168.1.20:47820")
        XCTAssertEqual(try XCTUnwrap(PeerHost("192.168.1.20:47821")).port, 47_821)
        XCTAssertEqual(try XCTUnwrap(PeerHost("pc:1")).text, "pc.local:1")
        XCTAssertEqual(try XCTUnwrap(PeerHost("fe80::1")).text, "[fe80::1]:47820")
        XCTAssertEqual(try XCTUnwrap(PeerHost("[fe80::1%en0]:47821")).text, "[fe80::1%en0]:47821")
    }

    func testRejectsBadInput() {
        for text in [
            "", "   ", "pc:0", "pc:65536", "pc:http", "-pc", ".pc", "pc-", "a..b", "pc name", "pc/x",
            "[fe80::1", "[fe80::1]x", "[pc]:1", "fe80::g1", "pc%en0", "smörgås", "http://pc",
            String(repeating: "a", count: 254)
        ] {
            XCTAssertNil(PeerHost(text), text)
        }
    }
}
