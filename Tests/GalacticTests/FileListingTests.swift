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

    // MARK: - Holding a read

    /// A FIFO standing where a folder was. A worker that comes to it waits in
    /// `open` until it is opened for writing, and then finds nothing to list.
    private final class Gate {
        let name: String
        private let folder: String
        private let kept: String
        private var fifo: String
        private var writer: Int32 = -1

        /// A worker came here, so this counts as read, and unlisted.
        var wasReached: Bool { writer >= 0 }

        init(_ name: String, in root: URL, keepingIn spare: URL) {
            self.name = name
            folder = root.appendingPathComponent(name).path
            kept = spare.appendingPathComponent(name).path
            fifo = folder
            XCTAssertEqual(rename(folder, kept), 0)
            XCTAssertEqual(mkfifo(folder, 0o600), 0)
        }

        /// Lets a waiting worker go on, and says whether one has come.
        @discardableResult
        func letThrough() -> Bool {
            // Refused until a reader waits. Then held open, so that one yet to
            // wake still finds a writer.
            if writer < 0 { writer = open(fifo, O_WRONLY | O_NONBLOCK) }
            return wasReached
        }

        /// Swapped, not moved: a worker on its way must find one or the other.
        func putBack() {
            XCTAssertEqual(renamex_np(kept, folder, UInt32(RENAME_SWAP)), 0)
            fifo = kept
        }

        deinit {
            if letThrough() { close(writer) }
        }
    }

    /// Twelve folders, each holding another. Eleven get gates: more than a
    /// read's workers, eight at most, can come to before it is stopped.
    private func makeTwelveFolders(_ prefix: String) throws {
        for number in 0..<12 { try touch("\(prefix)\(number)/in/file.txt") }
    }

    /// The root's folders in the order a read comes to them, which is the file
    /// system's. A slice sorts it away.
    private func foldersAsListed(startingWith prefix: String) throws -> [String] {
        let directory = try XCTUnwrap(opendir(root.path))
        defer { closedir(directory) }
        var names: [String] = []
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name.hasPrefix(prefix) { names.append(name) }
        }
        return names
    }

    private func gate(_ names: some Sequence<String>) throws -> [Gate] {
        let spare = FileManager.default.temporaryDirectory
            .appendingPathComponent("listing-gates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: spare, withIntermediateDirectories: true
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: spare) }
        return names.map { Gate($0, in: root, keepingIn: spare) }
    }

    /// Lets through each worker that comes to a gate, until the listing rests.
    private func rest(_ listing: FileListing, lettingThrough gates: [Gate]) async throws {
        let deadline = Date().addingTimeInterval(ChildWait.limit)
        while listing.reading != FileListing.Reading.none, Date() < deadline {
            gates.forEach { $0.letThrough() }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(listing.reading, FileListing.Reading.none, "the listing never rested")
    }

    private func pathsOnDisk(unlistedIn gates: [Gate]) -> [String] {
        let read = gates.filter(\.wasReached).map { $0.name + "/" }
        return pathsOnDisk().filter { path in !read.contains { path.hasPrefix($0) } }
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

    func testStoppingAReadThenGoingOnListsEveryPathOnce() async throws {
        try makeTwelveFolders("f")
        let expected = pathsOnDisk()

        // Stopped as it starts, wherever that lands.
        let early = makeListing()
        await rest(early) {
            early.readEverything()
            early.stop()
        }
        await rest(early) {
            early.readEverything()
            // Nothing is left when the stop came too late to matter.
            if !early.hasUnread { early.onChange() }
        }
        XCTAssertEqual(paths(early), expected)
        XCTAssertEqual(early.entryCount, expected.count)
        XCTAssertFalse(early.hasUnread)

        // Stopped part way through a level.
        let listing = makeListing(timeLimit: 0)
        await rest(listing) { listing.readTop() }
        let folders = try foldersAsListed(startingWith: "f")
        let first = try XCTUnwrap(folders.first)
        let gates = try gate(folders.dropFirst())

        listing.readEverything()
        XCTAssertTrue(
            ChildWait.until { gates.contains { $0.letThrough() } },
            "the read came to no gate")
        listing.stop()
        gates.forEach { $0.putBack() }
        try await rest(listing, lettingThrough: gates)

        XCTAssertTrue(
            paths(listing).contains("\(first)/in"),
            "precondition: a folder was read before the stop")
        XCTAssertFalse(
            paths(listing).contains("\(first)/in/file.txt"), "the stopped read went on")
        XCTAssertTrue(listing.hasUnread)

        await rest(listing) { listing.readEverything() }

        XCTAssertEqual(paths(listing), pathsOnDisk(unlistedIn: gates))
        XCTAssertEqual(listing.entryCount, pathsOnDisk(unlistedIn: gates).count)
        XCTAssertFalse(listing.hasUnread)
    }

    func testReadsReplacingOneAnotherListEveryPathOnce() async throws {
        try makeTwelveFolders("x")
        try makeTwelveFolders("y")
        let listing = makeListing(timeLimit: 0)
        await rest(listing) { listing.readTop() }
        let named = try foldersAsListed(startingWith: "x")
        let first = try XCTUnwrap(named.first)
        let firstGates = try gate(named.dropFirst())
        let secondGates = try gate(try foldersAsListed(startingWith: "y").dropFirst())

        listing.readFolders(named: ["x"])
        XCTAssertTrue(
            ChildWait.until { firstGates.contains { $0.letThrough() } },
            "the first read came to no gate")
        listing.readFolders(named: ["y"])
        firstGates.forEach { $0.putBack() }
        XCTAssertTrue(
            ChildWait.until {
                // The second read starts only once the first has ended.
                firstGates.forEach { $0.letThrough() }
                return secondGates.contains { $0.letThrough() }
            },
            "the second read came to no gate")
        secondGates.forEach { $0.putBack() }
        listing.readEverything()
        listing.readEverything()

        // What the first read sent is ahead of this on the queue.
        await drainMainQueue()
        XCTAssertTrue(
            paths(listing).contains("\(first)/in"), "a replaced read's finds were lost")

        let gates = firstGates + secondGates
        try await rest(listing, lettingThrough: gates)

        XCTAssertEqual(paths(listing), pathsOnDisk(unlistedIn: gates))
        XCTAssertEqual(listing.entryCount, pathsOnDisk(unlistedIn: gates).count)
        XCTAssertFalse(listing.hasUnread)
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
