import XCTest

@testable import Galactic

final class FileListingTextTests: XCTestCase {

    func testTheHeaderWhileReadingCounts() {
        XCTAssertEqual(
            FileListingText.header(isReading: true, count: 12_345, levelsRead: nil),
            "reading… \(12_345.formatted())"
        )
    }

    func testTheHeaderClaimsNoCountBeforeThereIsOne() {
        XCTAssertEqual(
            FileListingText.header(isReading: true, count: 0, levelsRead: nil),
            "reading…"
        )
    }

    /// Reading a folder that was named: the count is the news.
    func testReadingOutranksTheLevelsRead() {
        XCTAssertEqual(
            FileListingText.header(isReading: true, count: 7, levelsRead: 5),
            "reading… 7"
        )
    }

    func testTheHeaderStoppedShort() {
        XCTAssertEqual(
            FileListingText.header(isReading: false, count: 9, levelsRead: 5),
            "top 5 levels read"
        )
        XCTAssertEqual(
            FileListingText.header(isReading: false, count: 9, levelsRead: 1),
            "top level read"
        )
    }

    func testAFolderReadWholeSaysNothing() {
        XCTAssertNil(
            FileListingText.header(isReading: false, count: 9, levelsRead: nil)
        )
    }

    func testSearchDeeperShortensHome() {
        let home = NSHomeDirectory()

        XCTAssertEqual(
            FileListingText.searchDeeper(in: home + "/projects"),
            "Search deeper in ~/projects"
        )
        XCTAssertEqual(
            FileListingText.searchDeeper(in: home), "Search deeper in ~"
        )
        XCTAssertEqual(
            FileListingText.searchDeeper(in: "/opt/work"),
            "Search deeper in /opt/work"
        )
    }

    func testStopCountsWhatHasBeenRead() {
        XCTAssertEqual(
            FileListingText.stop(read: 312_000),
            "Stop · \(312_000.formatted()) read"
        )
    }
}
