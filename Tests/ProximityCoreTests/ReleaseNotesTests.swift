import ProximityCore
import XCTest

final class ReleaseNotesTests: XCTestCase {
    /// The body the release workflow and GitHub's generated notes produce (v0.4.0).
    private let generated = """
        This build is ad-hoc signed, not notarized. After unzipping, remove the quarantine flag before opening it:

        ```sh
        xattr -dr com.apple.quarantine "/Applications/MacBook Lock.app"
        ```

        Requires a Mac with Apple silicon (M1 or later) and macOS 14 or later. Intel Macs are not supported.


        ## What's Changed
        * Peer Lock v2: lock the paired Windows PC when MacBook Lock locks the Mac by @reuteras in https://github.com/reuteras/MacBook-lock/pull/16
        * Bump `actions/checkout` by @dependabot[bot] in https://github.com/reuteras/MacBook-lock/pull/17

        ## New Contributors
        * @someone made their first contribution in https://github.com/reuteras/MacBook-lock/pull/18

        **Full Changelog**: https://github.com/reuteras/MacBook-lock/compare/v0.3.5...v0.4.0
        """

    func testShowsOnlyTheChanges() {
        XCTAssertEqual(UpdateCheck.changes(fromNotes: generated), """
            • Peer Lock v2: lock the paired Windows PC when MacBook Lock locks the Mac (#16)
            • Bump actions/checkout (#17)
            """)
    }

    func testHandlesWindowsLineEndingsAndDashes() {
        let notes = "## What’s Changed\r\n- Fix [the log](https://example.com) by @a-b in https://github.com/o/r/pull/3\r\n"
        XCTAssertEqual(UpdateCheck.changes(fromNotes: notes), "• Fix the log (#3)")
    }

    func testPlainTextWithoutChangesSection() {
        let notes = """
            # Hand-written notes

            Fixes **the lock** check.
            ```sh
            xattr -dr x
            ```


            **Full Changelog**: https://github.com/o/r/compare/a...b
            """
        XCTAssertEqual(UpdateCheck.changes(fromNotes: notes), "Hand-written notes\n\nFixes the lock check.")
    }

    func testEmptyNotes() {
        XCTAssertEqual(UpdateCheck.changes(fromNotes: ""), "")
        XCTAssertEqual(UpdateCheck.changes(fromNotes: "## What's Changed\n\n**Full Changelog**: x"), "")
    }
}
