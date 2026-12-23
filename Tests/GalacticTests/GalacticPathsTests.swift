import XCTest

@testable import Galactic

/// The directory every host shares, and what keeps it private.
final class GalacticPathsTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-home-\(UUID().uuidString)")
        setenv("GALACTIC_HOME", home.path, 1)
        GalacticPaths.prepare()
    }

    override func tearDownWithError() throws {
        unsetenv("GALACTIC_HOME")
        try? FileManager.default.removeItem(at: home)
        try super.tearDownWithError()
    }

    func testPreparingMakesOnlyTheRootWhereItWasSent() throws {
        XCTAssertEqual(GalacticPaths.root.path, home.path)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: home.path),
            [".metadata_never_index"]
        )
    }

    /// Search results hold the text of files, so these are asserted rather than
    /// assumed.
    func testPreparingTheDirectoryMakesItPrivate() {
        let privacy = GalacticPaths.privacyHolds()
        XCTAssertTrue(privacy.excludedFromBackup, "Time Machine would copy it")
        XCTAssertTrue(privacy.spotlightMarker, "Spotlight would index it")
        XCTAssertTrue(privacy.permissions, "another user could read it")
    }

    func testPrivacyIsRestoredIfSomethingUndoesIt() throws {
        try FileManager.default.removeItem(
            at: home.appendingPathComponent(".metadata_never_index")
        )
        XCTAssertFalse(GalacticPaths.privacyHolds().spotlightMarker)
        GalacticPaths.prepare()
        XCTAssertTrue(GalacticPaths.privacyHolds().spotlightMarker)
    }
}
