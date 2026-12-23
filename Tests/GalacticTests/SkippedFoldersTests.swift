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

    // MARK: - The built-in list

    func testAHomeRootSkipsMoreThanARepositoryDoes() {
        let list = SkippedFolders.skipList(forRoot: userHome)

        XCTAssertTrue(list.contains("Library"))
        XCTAssertTrue(list.contains("Photos Library.photoslibrary"))
        XCTAssertTrue(list.contains("OrbStack"))
        XCTAssertTrue(list.contains("go"))
        XCTAssertTrue(
            list.isSuperset(of: SkippedFolders.defaultSkipList),
            "the project noise still has to be skipped inside a home directory"
        )
    }

    /// A repository may hold a directory called `Library`, and skipping it there
    /// would hide real source — which is why the home entries are not simply
    /// merged into the default list.
    func testARepositoryRootDoesNotSkipLibrary() {
        let list = SkippedFolders.skipList(forRoot: repository)

        XCTAssertFalse(list.contains("Library"))
        XCTAssertFalse(
            list.contains("go"),
            "a Go package's own directory is source, not a module cache"
        )
        XCTAssertEqual(list, SkippedFolders.defaultSkipList)
    }

    /// The point of deriving it: the same root gives the same answer to every
    /// caller, so two applications cannot disagree about one folder.
    func testTheAnswerDependsOnlyOnTheRoot() {
        XCTAssertEqual(
            SkippedFolders.skipList(forRoot: userHome),
            SkippedFolders.skipList(forRoot: userHome)
        )
        // And a trailing slash is the same root.
        XCTAssertEqual(
            SkippedFolders.skipList(forRoot: userHome),
            SkippedFolders.skipList(
                forRoot: URL(fileURLWithPath: NSHomeDirectory() + "/")
            )
        )
    }

    func testARootAboveTheHomeDirectoryAlsoCoversIt() {
        XCTAssertTrue(
            SkippedFolders.coversHomeDirectory("/"),
            "the root of the volume takes in the home directory"
        )
        XCTAssertTrue(
            SkippedFolders.coversHomeDirectory(
                FilePaths.canonical(userHome.deletingLastPathComponent())
            ),
            "the directory holding every user takes in this one"
        )
        XCTAssertFalse(
            SkippedFolders.coversHomeDirectory("/tmp/some-checkout")
        )
    }

    // MARK: - A file that isn't there, or can't be used

    func testReadingWithNoFileCreatesNothing() throws {
        XCTAssertEqual(try SkippedFolders.changes(), .init())
        XCTAssertEqual(SkippedFolders.all(), SkippedFolders.homeSkipList)
        XCTAssertFalse(exists(home))
    }

    func testADamagedFileIsNotOverwritten() throws {
        GalacticPaths.prepare()
        let damaged = Data("{\"added\": [\"Pictures\"".utf8)
        try damaged.write(to: SkippedFolders.file)

        XCTAssertThrowsError(try SkippedFolders.skip("Movies"))
        XCTAssertThrowsError(try SkippedFolders.unskip("node_modules"))
        XCTAssertEqual(SkippedFolders.all(), SkippedFolders.homeSkipList)
        XCTAssertEqual(try Data(contentsOf: SkippedFolders.file), damaged)
    }

    func testAFileThatCannotBeOpenedIsNotReplaced() throws {
        try SkippedFolders.skip("Pictures")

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
        GalacticPaths.prepare()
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
        GalacticPaths.prepare()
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
