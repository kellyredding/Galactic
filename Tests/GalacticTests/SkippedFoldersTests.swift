import XCTest

@testable import Galactic

final class SkippedFoldersTests: XCTestCase {

    private let repository = URL(fileURLWithPath: "/tmp/some-checkout")
    private let userHome = URL(fileURLWithPath: NSHomeDirectory())
    private var home: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-home-\(UUID().uuidString)")
        setenv("GALACTIC_HOME", home.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("GALACTIC_HOME")
        try? FileManager.default.removeItem(at: home)
        try super.tearDownWithError()
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: - The list

    func testAnAddedNameIsSkippedEverywhere() throws {
        try SkippedFolders.skip("  Pictures\n")

        XCTAssertTrue(SkippedFolders.list(forRoot: repository).contains("Pictures"))
        XCTAssertTrue(SkippedFolders.list(forRoot: userHome).contains("Pictures"))
        XCTAssertTrue(SkippedFolders.all().contains("Pictures"))

        try SkippedFolders.unskip("Pictures")
        XCTAssertEqual(try SkippedFolders.changes(), .init())
    }

    func testABlankNameIsIgnored() throws {
        try SkippedFolders.skip(" \n")
        XCTAssertFalse(exists(SkippedFolders.file))
    }

    func testABuiltInNameCanBeRemovedAndRestored() throws {
        try SkippedFolders.unskip("node_modules")
        XCTAssertFalse(
            SkippedFolders.list(forRoot: repository).contains("node_modules")
        )
        XCTAssertFalse(SkippedFolders.all().contains("node_modules"))

        try SkippedFolders.skip("node_modules")
        XCTAssertTrue(
            SkippedFolders.list(forRoot: repository).contains("node_modules")
        )
    }

    func testLibraryIsSkippedForHomeAndNotForARepository() {
        XCTAssertTrue(SkippedFolders.list(forRoot: userHome).contains("Library"))
        XCTAssertFalse(SkippedFolders.list(forRoot: repository).contains("Library"))
        XCTAssertTrue(SkippedFolders.all().contains("Library"))
    }

    // MARK: - Names the catalog held

    func testTheCatalogIsCopiedOnceAndThenIgnored() throws {
        let catalog = try XCTUnwrap(FileIndexCatalog())
        catalog.setSkipListEntry(name: "Pictures", skipped: true)
        catalog.setSkipListEntry(name: "node_modules", skipped: false)

        let copied = SkippedFolders.Changes(
            added: ["Pictures"], removed: ["node_modules"]
        )
        XCTAssertEqual(try SkippedFolders.changes(), copied)
        XCTAssertTrue(exists(SkippedFolders.file))

        catalog.setSkipListEntry(name: "Movies", skipped: true)
        catalog.clearSkipListEntry(name: "Pictures")
        XCTAssertEqual(try SkippedFolders.changes(), copied)
    }

    func testAChangeMadeBeforeAnyReadKeepsTheCatalogNames() throws {
        let catalog = try XCTUnwrap(FileIndexCatalog())
        catalog.setSkipListEntry(name: "Pictures", skipped: true)

        try SkippedFolders.skip("Movies")
        XCTAssertEqual(try SkippedFolders.changes().added, ["Pictures", "Movies"])
    }

    func testReadingWithNoCatalogCreatesNothing() throws {
        XCTAssertEqual(try SkippedFolders.changes(), .init())
        XCTAssertEqual(SkippedFolders.all(), FileCorpusBuilder.homeSkipList)
        XCTAssertFalse(exists(home))
    }

    func testAChangeWithNoCatalogDoesNotCreateOne() throws {
        try SkippedFolders.skip("Pictures")
        XCTAssertFalse(exists(FileIndexPaths.catalogFile))
    }

    func testACatalogThatCannotBeReadIsCopiedOnceItCan() throws {
        FileIndexPaths.prepare()
        try Data(repeating: 0xAB, count: 40_000).write(to: FileIndexPaths.catalogFile)

        XCTAssertThrowsError(try SkippedFolders.changes())
        XCTAssertThrowsError(try SkippedFolders.skip("Movies"))
        XCTAssertEqual(SkippedFolders.all(), FileCorpusBuilder.homeSkipList)
        XCTAssertFalse(
            exists(SkippedFolders.file), "a failed read was saved as no names"
        )

        try FileManager.default.removeItem(at: FileIndexPaths.indexDirectory)
        let catalog = try XCTUnwrap(FileIndexCatalog())
        catalog.setSkipListEntry(name: "Pictures", skipped: true)
        XCTAssertEqual(try SkippedFolders.changes().added, ["Pictures"])
    }

    // MARK: - A file that can't be used

    func testADamagedFileIsNotOverwritten() throws {
        FileIndexPaths.prepare()
        let damaged = Data("{\"added\": [\"Pictures\"".utf8)
        try damaged.write(to: SkippedFolders.file)

        XCTAssertThrowsError(try SkippedFolders.skip("Movies"))
        XCTAssertThrowsError(try SkippedFolders.unskip("node_modules"))
        XCTAssertEqual(SkippedFolders.all(), FileCorpusBuilder.homeSkipList)
        XCTAssertEqual(try Data(contentsOf: SkippedFolders.file), damaged)
    }

    func testAFileThatCannotBeOpenedIsNotReplacedFromTheCatalog() throws {
        let catalog = try XCTUnwrap(FileIndexCatalog())
        try SkippedFolders.skip("Pictures")
        catalog.setSkipListEntry(name: "Movies", skipped: true)

        let manager = FileManager.default
        let path = SkippedFolders.file.path
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        XCTAssertThrowsError(try SkippedFolders.changes())
        XCTAssertThrowsError(try SkippedFolders.skip("Music"))

        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        XCTAssertEqual(try SkippedFolders.changes().added, ["Pictures"])
    }

    // MARK: - The settings card

    func testTheCardKeepsTheTypedNameUntilAddingWorks() throws {
        FileIndexPaths.prepare()
        let damaged = Data("not json".utf8)
        try damaged.write(to: SkippedFolders.file)
        var card = SkippedFoldersList()
        card.load()
        XCTAssertEqual(
            card.problem,
            "Your saved names couldn't be read, so this is the built-in list."
        )
        try FileManager.default.removeItem(at: SkippedFolders.file)
        card.load()
        XCTAssertNil(card.problem)

        try damaged.write(to: SkippedFolders.file)
        card.newName = "Movies"
        card.add()
        XCTAssertEqual(
            card.problem,
            "Nothing changed: the saved list couldn't be read or written."
        )
        XCTAssertEqual(card.newName, "Movies")
        XCTAssertFalse(card.names.contains("Movies"))

        try FileManager.default.removeItem(at: SkippedFolders.file)
        card.add()
        XCTAssertNil(card.problem)
        XCTAssertEqual(card.newName, "")
        XCTAssertTrue(card.names.contains("Movies"))
    }

    func testTheCardSaysWhenRemovingFails() throws {
        FileIndexPaths.prepare()
        try Data("not json".utf8).write(to: SkippedFolders.file)
        var card = SkippedFoldersList()
        card.load()

        card.remove("node_modules")
        XCTAssertEqual(
            card.problem,
            "Nothing changed: the saved list couldn't be read or written."
        )
        XCTAssertTrue(card.names.contains("node_modules"))

        try FileManager.default.removeItem(at: SkippedFolders.file)
        card.remove("node_modules")
        XCTAssertNil(card.problem)
        XCTAssertFalse(card.names.contains("node_modules"))
    }

    func testTheCardMarksANameHomeOnlyUntilSomeoneAddsIt() {
        var card = SkippedFoldersList()
        card.load()
        XCTAssertTrue(card.homeOnly.contains("Library"))
        XCTAssertFalse(card.homeOnly.contains("node_modules"))

        card.newName = "Library"
        card.add()
        XCTAssertTrue(card.names.contains("Library"))
        XCTAssertFalse(card.homeOnly.contains("Library"))
    }
}
