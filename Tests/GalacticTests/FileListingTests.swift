import XCTest

@testable import Galactic

/// A time limit of nothing reads one level, because each worker reads a folder
/// before it looks at the clock.
@MainActor
final class FileListingTests: XCTestCase {

    private var root: URL!
    private var home: URL!

    override func setUp() async throws {
        try await super.setUp()
        let temporary = FileManager.default.temporaryDirectory
        root = temporary.appendingPathComponent("listing-\(UUID().uuidString)")
        home = temporary.appendingPathComponent("galactic-home-\(UUID().uuidString)")
        setenv("GALACTIC_HOME", home.path, 1)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true
        )
    }

    override func tearDown() async throws {
        unsetenv("GALACTIC_HOME")
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: home)
        try await super.tearDown()
    }

    // MARK: - Helpers

    @discardableResult
    private func touch(_ relative: String) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("x".utf8).write(to: url)
        return url
    }

    private func outsideFolder() throws -> URL {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("listing-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: outside, withIntermediateDirectories: true
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        try Data("x".utf8).write(to: outside.appendingPathComponent("inside.md"))
        return outside
    }

    private func link(_ relative: String, to destination: URL) throws {
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent(relative), withDestinationURL: destination
        )
    }

    private func makeListing(
        skipping: Set<String> = [], timeLimit: TimeInterval = 600
    ) -> FileListing {
        FileListing(root: root, skipping: skipping, timeLimit: timeLimit)
    }

    /// Run `action`, which starts a read, and wait for the listing to rest.
    private func rest(_ listing: FileListing, after action: () -> Void) async {
        let rested = expectation(description: "the listing rests")
        var hasRested = false
        listing.onChange = { [weak listing] in
            guard !hasRested, listing?.reading == FileListing.Reading.none else { return }
            hasRested = true
            rested.fulfill()
        }
        action()
        await fulfillment(of: [rested], timeout: 60)
        listing.onChange = {}
    }

    private func readWhole(skipping: Set<String> = []) async -> FileListing {
        let listing = makeListing(skipping: skipping)
        await rest(listing) { listing.readEverything() }
        return listing
    }

    /// Every path listed, in order, with any repeat kept.
    private func paths(_ listing: FileListing) -> [String] {
        listing.slices.flatMap { slice in
            (0..<slice.corpus.entryCount).map { slice.corpus.relativePath(at: $0) }
        }.sorted()
    }

    private func pathsOnDisk() -> [String] {
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey]
        )!
        return enumerator.compactMap { item in
            (item as? URL).flatMap { FilePaths.relativePath(of: $0, under: root) }
        }.sorted()
    }

    /// Lets a read get some way in before the next line, however far that is.
    private func spin(microseconds: Int) {
        let end = DispatchTime.now() + .microseconds(microseconds)
        while DispatchTime.now() < end {}
    }

    // MARK: - Reading

    func testASmallTreeIsReadWhole() async throws {
        for path in [
            "a.txt", "nested/b.txt", "nested/deeper/c.txt", ".hidden",
            "nested/.hidden-too", "name with spaces.txt", "café.md",
            "Résumés/naïve.md",
        ] {
            try touch(path)
        }
        let listing = makeListing()
        await rest(listing) { listing.readTop() }

        XCTAssertEqual(paths(listing), pathsOnDisk())
        XCTAssertEqual(listing.entryCount, pathsOnDisk().count)
        XCTAssertFalse(listing.hasUnread)
        XCTAssertEqual(listing.levelsRead, 3)
    }

    func testAnEmptyFolderIsReadWhole() async {
        let listing = await readWhole()

        XCTAssertEqual(paths(listing), [])
        XCTAssertTrue(listing.slices.isEmpty)
        XCTAssertFalse(listing.hasUnread)
    }

    func testATimeLimitOfNothingReadsOnlyTheTopLevel() async throws {
        try touch("top.txt")
        try touch("alpha/one.txt")
        let listing = makeListing(timeLimit: 0)
        await rest(listing) { listing.readTop() }

        XCTAssertEqual(paths(listing), ["alpha", "top.txt"])
        XCTAssertEqual(listing.levelsRead, 1)
        XCTAssertTrue(listing.hasUnread)
    }

    func testAFolderLargerThanAPieceIsListedOnce() async throws {
        let big = root.appendingPathComponent("big")
        try FileManager.default.createDirectory(
            at: big, withIntermediateDirectories: true
        )
        for index in 0..<200 {
            close(open(big.path + "/\(index)", O_CREAT | O_WRONLY, 0o644))
        }
        XCTAssertEqual(
            FileListing.Sizes(), .init(piece: 16_384, buffer: 131_072),
            "the shipped sizes")
        // Shrunk so that the folder is more than a piece, and more than one
        // call's worth of entries.
        let listing = FileListing(
            root: root, skipping: [], sizes: .init(piece: 64, buffer: 4_096))
        await rest(listing) { listing.readEverything() }

        let listed = paths(listing)
        XCTAssertEqual(listed.count, 201)
        XCTAssertEqual(Set(listed).count, 201)
        XCTAssertEqual(listing.entryCount, 201)
    }

    // MARK: - Named folders

    func testOnlyTheNamedFolderIsReadAndTheSameWordsDoNothing() async throws {
        try touch("Alpha/one.txt")
        try touch("beta/two.txt")
        let listing = makeListing(timeLimit: 0)
        await rest(listing) { listing.readTop() }
        await rest(listing) { listing.readFolders(named: ["alpha"]) }

        XCTAssertEqual(paths(listing), ["Alpha", "Alpha/one.txt", "beta"])
        XCTAssertTrue(listing.hasUnread)
        XCTAssertEqual(listing.levelsRead, 1)

        listing.onChange = { XCTFail("the same words started a read") }
        listing.readFolders(named: ["alpha"])
        XCTAssertEqual(listing.reading, .none)
    }

    func testWordsAskedForDuringTheFirstReadAreActedOnWhenItEnds() async throws {
        try touch("alpha/one.txt")
        try touch("beta/two.txt")
        let listing = makeListing(timeLimit: 0)
        await rest(listing) {
            listing.readTop()
            listing.readFolders(named: ["alpha"])
            XCTAssertEqual(listing.reading, .top)
        }

        XCTAssertEqual(paths(listing), ["alpha", "alpha/one.txt", "beta"])
    }

    func testStoppingTheFirstReadStartsNoOther() async throws {
        try touch("alpha/one.txt")
        let listing = makeListing()
        var readings: [FileListing.Reading] = []
        let rested = expectation(description: "the listing rests")
        listing.onChange = { [weak listing] in
            guard let listing else { return }
            readings.append(listing.reading)
            if listing.reading == .none { rested.fulfill() }
        }
        listing.readTop()
        listing.readFolders(named: ["alpha"])
        listing.stop()
        await fulfillment(of: [rested], timeout: 60)

        XCTAssertFalse(readings.contains(.named))
    }

    // MARK: - Nothing lost, nothing twice

    func testReadingEverythingAfterALimitedReadFindsTheRestOnce() async throws {
        for path in ["a/b/c/d.txt", "a/e.txt", "f/g/h.txt", "i.txt"] {
            try touch(path)
        }
        let listing = makeListing(timeLimit: 0)
        await rest(listing) { listing.readTop() }
        await rest(listing) { listing.readEverything() }

        XCTAssertEqual(paths(listing), pathsOnDisk())
        XCTAssertEqual(listing.entryCount, pathsOnDisk().count)
        XCTAssertFalse(listing.hasUnread)
    }

    private func makeFiveHundredFolders() throws {
        for outer in 0..<20 {
            for inner in 0..<25 {
                try touch("d\(outer)/e\(inner)/file.txt")
            }
        }
    }

    /// Where each stop lands varies with the machine. Every landing has to
    /// give the same answer.
    func testStoppingAReadThenGoingOnListsEveryPathOnce() async throws {
        try makeFiveHundredFolders()
        let expected = pathsOnDisk()

        for delay in [0, 100, 300, 600, 1_000, 2_000, 4_000, 8_000] {
            let listing = makeListing()
            await rest(listing) {
                listing.readEverything()
                spin(microseconds: delay)
                listing.stop()
            }
            await rest(listing) {
                listing.readEverything()
                // Nothing is left when the stop came too late to matter.
                if !listing.hasUnread { listing.onChange() }
            }

            XCTAssertEqual(paths(listing), expected, "stopped after \(delay) µs")
            XCTAssertEqual(listing.entryCount, expected.count)
            XCTAssertFalse(listing.hasUnread)
        }
    }

    func testReadsReplacingOneAnotherListEveryPathOnce() async throws {
        try makeFiveHundredFolders()
        let expected = pathsOnDisk()

        for delay in [0, 100, 300, 600, 1_000, 2_000, 4_000, 8_000] {
            let listing = makeListing(timeLimit: 0)
            await rest(listing) { listing.readTop() }
            await rest(listing) {
                listing.readFolders(named: ["d1"])
                spin(microseconds: delay)
                listing.readFolders(named: ["e2"])
                spin(microseconds: delay)
                listing.readEverything()
                spin(microseconds: delay)
                listing.readEverything()
            }

            XCTAssertEqual(paths(listing), expected, "replaced after \(delay) µs")
            XCTAssertEqual(listing.entryCount, expected.count)
            XCTAssertFalse(listing.hasUnread)
        }
    }

    func testADroppedListingIsNotKeptAliveByItsRead() throws {
        try touch("alpha/one.txt")
        weak var dropped: FileListing?
        var listing: FileListing? = makeListing()
        dropped = listing
        listing?.readEverything()
        listing = nil

        XCTAssertNil(dropped)
    }

    // MARK: - Words

    func testFolderWordsAreEveryWordButTheLast() {
        XCTAssertEqual(FileListing.folderWords(in: "galaxy sessionrow"), ["galaxy"])
        XCTAssertEqual(FileListing.folderWords(in: "Galaxy"), ["galaxy"])
        XCTAssertEqual(FileListing.folderWords(in: "a b c"), ["a", "b"])
        XCTAssertEqual(FileListing.folderWords(in: ""), [])
    }

    // MARK: - Links

    func testALinkedFolderIsRead() async throws {
        try link("linked", to: try outsideFolder())
        let listing = await readWhole()

        XCTAssertEqual(paths(listing), ["linked", "linked/inside.md"])
    }

    func testAFolderLinkedTwiceIsReadOnce() async throws {
        let outside = try outsideFolder()
        try link("first", to: outside)
        try link("second", to: outside)
        let listed = paths(await readWhole())

        XCTAssertEqual(listed.count, 3, "\(listed)")
        XCTAssertTrue(listed.contains("first") && listed.contains("second"))
        XCTAssertEqual(listed.filter { $0.hasSuffix("/inside.md") }.count, 1)
    }

    func testALinkToTheRootEnds() async throws {
        try touch("real.txt")
        try link("loop", to: root)
        let listing = await readWhole()

        XCTAssertEqual(paths(listing), ["real.txt"])
    }

    /// Crystal installs shards into `lib/`, and each holds a `lib` link back
    /// at the parent `lib`.
    func testLinksBackIntoAFolderAboveThemAreLeftOut() async throws {
        try touch("a/lib/x/file.txt")
        try touch("a/lib/y/file.txt")
        for shard in ["x", "y"] {
            try FileManager.default.createSymbolicLink(
                atPath: root.appendingPathComponent("a/lib/\(shard)/lib").path,
                withDestinationPath: "../../lib"
            )
        }
        let listing = await readWhole()

        XCTAssertEqual(
            paths(listing),
            [
                "a", "a/lib", "a/lib/x", "a/lib/x/file.txt", "a/lib/y",
                "a/lib/y/file.txt",
            ]
        )
    }

    func testALinkedFileIsAFile() async throws {
        try link("alias.txt", to: try touch("target.txt"))
        let listing = await readWhole()

        XCTAssertEqual(paths(listing), ["alias.txt", "target.txt"])
        for slice in listing.slices {
            for index in 0..<slice.corpus.entryCount {
                XCTAssertFalse(slice.corpus.isDirectory(at: index))
            }
        }
    }

    // MARK: - Policy

    func testSavedSkippedNamesApplyWithoutBeingPassedIn() async throws {
        try SkippedFolders.skip("vendor")
        try SkippedFolders.unskip("build")
        try touch("vendor/dep.rb")
        try touch("build/out.o")
        let listing = FileListing(root: root)
        await rest(listing) { listing.readEverything() }

        XCTAssertEqual(paths(listing), ["build", "build/out.o"])
    }

    func testFoldersAreMarkedAsFolders() async throws {
        try touch("src/main.swift")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("empty"),
            withIntermediateDirectories: true
        )
        let listing = await readWhole()

        let folders = listing.slices.flatMap { slice in
            (0..<slice.corpus.entryCount)
                .filter { slice.corpus.isDirectory(at: $0) }
                .map { slice.corpus.relativePath(at: $0) }
        }
        XCTAssertEqual(folders.sorted(), ["empty", "src"])
    }

    func testASkippedNameAppliesToFoldersAndNotFiles() async throws {
        try touch("build/artifact.o")
        try touch("src/build")  // a *file* of the skipped name
        try touch("src/main.swift")
        let listing = await readWhole(skipping: ["build"])

        XCTAssertEqual(paths(listing), ["src", "src/build", "src/main.swift"])
    }

    func testModificationTimeMatchesTheFileSystem() async throws {
        let url = try touch("dated.txt")
        let actual = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]
                as? Date
        )
        let listing = await readWhole()
        let corpus = try XCTUnwrap(listing.slices.first).corpus

        XCTAssertEqual(
            corpus.modified(at: 0).timeIntervalSince1970,
            actual.timeIntervalSince1970,
            accuracy: 86_400
        )
    }
}
