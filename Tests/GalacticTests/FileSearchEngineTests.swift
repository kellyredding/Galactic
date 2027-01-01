import XCTest

@testable import Galactic

/// The engine, against a real temp directory.
///
/// The scanner's rules are asserted from string literals in
/// `FileSearchScannerTests`; what only this file can assert is the part that
/// depends on the listing and the filesystem — that the skipped folders are not
/// searched, that a file listed but no longer on disk is a skip rather than a
/// failure, what a folder cut short does, and that the counts in the header
/// mean what they say.
///
/// A time limit of nothing lists one level, because each worker reads a folder
/// before it looks at the clock.
@MainActor
final class FileSearchEngineTests: XCTestCase {

    private var home: URL!
    private var root: URL!
    /// Held by the test: a dropped engine delivers nothing.
    private var engine: FileSearchEngine!

    override func setUp() async throws {
        try await super.setUp()
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-search-home-\(UUID().uuidString)")
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-search-root-\(UUID().uuidString)")
        setenv("GALACTIC_HOME", home.path, 1)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true
        )
        engine = FileSearchEngine()
    }

    override func tearDown() async throws {
        engine.cancel()
        unsetenv("GALACTIC_HOME")
        try? FileManager.default.removeItem(at: home)
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    // MARK: - Harness

    private func write(_ relative: String, _ contents: String) throws {
        try writeBytes(relative, Array(contents.utf8))
    }

    private func writeBytes(_ relative: String, _ bytes: [UInt8]) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(bytes).write(to: url)
    }

    private func query(
        _ text: String, caseSensitive: Bool = false, context: Int = 0
    ) -> FileSearchQuery {
        FileSearchQuery(
            text: text, isCaseSensitive: caseSensitive, contextLines: context
        )
    }

    private func search(
        _ text: String,
        caseSensitive: Bool = false,
        context: Int = 0,
        deeper: Bool = false,
        limits: FileSearchEngine.Limits = .default,
        onProgress: @escaping (FileSearchEngine.Progress) -> Void = { _ in }
    ) async -> FileSearchRun {
        await withCheckedContinuation { continuation in
            var resumed = false
            engine.search(
                query: query(text, caseSensitive: caseSensitive, context: context),
                root: root,
                deeper: deeper,
                limits: limits,
                onProgress: onProgress,
                onFinished: { run in
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: run)
                }
            )
        }
    }

    private func cutShort() {
        engine.makeListing = { FileListing(root: $0, timeLimit: 0) }
    }

    /// Fulfilled when `listing` rests, after the engine has answered that and
    /// then `afterwards` has run. Call it once the search has started.
    private func rested(
        _ listing: FileListing, afterwards: @escaping () -> Void = {}
    ) -> XCTestExpectation {
        let rested = expectation(description: "the listing rests")
        let engineChange = listing.onChange
        listing.onChange = { [weak listing] in
            engineChange()
            guard listing?.reading == FileListing.Reading.none else { return }
            afterwards()
            rested.fulfill()
        }
        return rested
    }

    /// A slice naming these files, whether or not they exist.
    private func slice(naming paths: [String]) -> FileMatcher.Slice {
        var writer = FileCorpusWriter()
        for path in paths {
            writer.add(relativePath: path, modified: nil, isDirectory: false)
        }
        return FileMatcher.Slice(
            corpus: writer.finish(root: FilePaths.canonical(root))
        )
    }

    private func scan(
        _ text: String,
        over slice: FileMatcher.Slice,
        isWhole: Bool = true,
        limits: FileSearchEngine.Limits = .default,
        onBatch: (Int, Int) -> Void = { _, _ in }
    ) -> FileSearchRun {
        FileSearchEngine.run(
            query: query(text),
            slices: [slice],
            root: FilePaths.canonical(root),
            skipped: [],
            isWhole: isWhole,
            limits: limits,
            cancellation: FileMatcher.Cancellation(),
            onBatch: onBatch
        )
    }

    // MARK: - Finding things

    func testFindsAMatchInOneFileOfSeveral() async throws {
        try write("a.swift", "let x = 1\n")
        try write("b.swift", "let needle = 2\n")
        try write("c.swift", "let y = 3\n")

        let run = await search("needle")

        XCTAssertEqual(run.files.count, 1)
        XCTAssertEqual(run.files.first?.relativePath, "b.swift")
        XCTAssertEqual(run.matchCount, 1)
        XCTAssertTrue(run.coversWholeFolder)
    }

    func testResultsAreInFileOrder() async throws {
        try write("z.swift", "needle\n")
        try write("a.swift", "needle\n")
        try write("m/inner.swift", "needle\n")

        let run = await search("needle")

        XCTAssertEqual(
            run.files.map(\.relativePath), ["a.swift", "m/inner.swift", "z.swift"]
        )
    }

    func testNoMatchesIsAnEmptyRunRatherThanAFailure() async throws {
        try write("a.swift", "nothing here\n")

        let run = await search("needle")

        XCTAssertTrue(run.isEmpty)
        XCTAssertEqual(run.matchCount, 0)
        XCTAssertNil(run.truncation)
        XCTAssertGreaterThan(
            run.filesScanned, 0, "the file was still read to find that out"
        )
    }

    func testAnEmptyFolderIsAWholeRunThatFindsNothing() async {
        let run = await search("needle")

        XCTAssertTrue(run.isEmpty)
        XCTAssertEqual(run.filesConsidered, 0)
        XCTAssertTrue(run.coversWholeFolder)
    }

    func testAnEmptyQueryFindsNothing() async throws {
        try write("a.swift", "anything\n")

        let run = await search("")

        XCTAssertTrue(run.isEmpty)
    }

    func testCaseSensitivityIsHonoured() async throws {
        try write("a.swift", "Needle and needle\n")

        let sensitive = await search("needle", caseSensitive: true)
        let insensitive = await search("needle", caseSensitive: false)

        XCTAssertEqual(sensitive.matchCount, 1)
        XCTAssertEqual(insensitive.matchCount, 2)
    }

    func testTheQueryTravelsWithTheRun() async throws {
        try write("a.swift", "needle\n")

        let run = await search("needle", caseSensitive: true, context: 3)

        XCTAssertEqual(run.query.text, "needle")
        XCTAssertTrue(run.query.isCaseSensitive)
        XCTAssertEqual(run.query.contextLines, 3)
        XCTAssertEqual(run.root, FilePaths.canonical(root))
    }

    func testContextLinesReachTheResult() async throws {
        try write("a.swift", "one\ntwo\nneedle\nfour\nfive\n")

        let run = await search("needle", context: 1)

        let block = try XCTUnwrap(run.files.first?.blocks.first)
        XCTAssertEqual(block.map(\.line), [2, 3, 4])
        XCTAssertEqual(block.filter(\.isMatch).map(\.line), [3])
    }

    // MARK: - A folder cut short

    func testAFolderCutShortIsSearchedNearItsTopAndSaysSo() async throws {
        try write("top.txt", "needle\n")
        try write("nested/deep.txt", "needle\n")
        cutShort()

        let run = await search("needle")

        XCTAssertEqual(run.files.map(\.relativePath), ["top.txt"])
        XCTAssertFalse(run.coversWholeFolder)
    }

    func testADeeperSearchReadsAllOfIt() async throws {
        try write("top.txt", "needle\n")
        try write("nested/deep.txt", "needle\n")
        cutShort()

        let run = await search("needle", deeper: true)

        XCTAssertEqual(
            run.files.map(\.relativePath), ["nested/deep.txt", "top.txt"]
        )
        XCTAssertTrue(run.coversWholeFolder)
    }

    func testARunCutShortShowsItsFilesInPathOrder() throws {
        try write("z.txt", "needle\n")
        try write("a/inner.txt", "needle\n")

        let run = scan(
            "needle", over: slice(naming: ["z.txt", "a/inner.txt"]), isWhole: false
        )

        XCTAssertEqual(run.files.map(\.relativePath), ["a/inner.txt", "z.txt"])
    }

    /// More files than any one batch holds. None exists, which costs one failed
    /// `stat` each.
    func testTheTimeLimitEndsOnlyARunCutShort() {
        let count = 512 * ProcessInfo.processInfo.activeProcessorCount + 1_024
        let many = slice(naming: (0..<count).map { "f\($0)" })
        let noTime = FileSearchEngine.Limits(secondsReading: 0)
        var short: [Int] = []
        var whole: [Int] = []

        let cut = scan(
            "needle", over: many, isWhole: false, limits: noTime,
            onBatch: { read, _ in short.append(read) }
        )
        _ = scan(
            "needle", over: many, limits: noTime,
            onBatch: { read, _ in whole.append(read) }
        )

        XCTAssertEqual(short.count, 1, "one batch is read whatever the time")
        XCTAssertLessThan(short.last ?? count, count)
        XCTAssertEqual(cut.filesConsidered, count)
        XCTAssertFalse(cut.coversWholeFolder)
        XCTAssertEqual(whole.last, count)
    }

    func testFilesAreOrderedByPathOrNearestFirst() {
        let paths = ["/r/b/c/d.txt", "/r/z.txt", "/r/b/a.txt", "/r/a.txt"]

        XCTAssertEqual(
            FileSearchEngine.ordered(paths, nearestFirst: false),
            ["/r/a.txt", "/r/b/a.txt", "/r/b/c/d.txt", "/r/z.txt"]
        )
        XCTAssertEqual(
            FileSearchEngine.ordered(paths, nearestFirst: true),
            ["/r/a.txt", "/r/z.txt", "/r/b/a.txt", "/r/b/c/d.txt"]
        )
    }

    // MARK: - Progress

    func testProgressCountsTheListingAndThenTheFiles() async throws {
        try write("a.txt", "needle\n")
        try write("b.txt", "needle\n")
        var progress: [FileSearchEngine.Progress] = []

        _ = await search("needle", onProgress: { progress.append($0) })

        XCTAssertEqual(progress.first, .listing(0))
        XCTAssertEqual(progress.last, .reading(2, of: 2))
    }

    // MARK: - What is not read

    func testABinaryFileIsSkipped() async throws {
        try writeBytes("bin.dat", Array("needle".utf8) + [0])
        try write("a.swift", "needle\n")

        let run = await search("needle")

        XCTAssertEqual(run.files.map(\.relativePath), ["a.swift"])
    }

    func testAnOversizedFileIsSkipped() async throws {
        try write("big.txt", String(repeating: "needle\n", count: 200))
        try write("small.txt", "needle\n")

        let run = await search(
            "needle",
            limits: FileSearchEngine.Limits(bytesPerFile: 100)
        )

        XCTAssertEqual(run.files.map(\.relativePath), ["small.txt"])
    }

    func testAnEmptyFileIsSkipped() async throws {
        try write("empty.txt", "")

        let run = await search("needle")

        XCTAssertEqual(
            run.filesScanned, 0, "nothing to read means nothing was read"
        )
    }

    /// The picker cannot show a file in here, so a search must not find one
    /// either.
    func testASkippedDirectoryIsNotSearched() async throws {
        try write("src/a.swift", "needle\n")
        try write("node_modules/dep.js", "needle\n")
        engine.makeListing = { FileListing(root: $0, skipping: ["node_modules"]) }

        let run = await search("needle")

        XCTAssertEqual(run.files.map(\.relativePath), ["src/a.swift"])
        XCTAssertTrue(
            run.skippedNames.contains("node_modules"),
            "and the run says what it did not look at"
        )
    }

    /// A listed path is a claim, not a guarantee. A file deleted between the
    /// listing and the read must not fail the run.
    func testAFileDeletedSinceListingIsSkipped() throws {
        try write("here.swift", "needle\n")

        let run = scan("needle", over: slice(naming: ["gone.swift", "here.swift"]))

        XCTAssertEqual(run.files.map(\.relativePath), ["here.swift"])
    }

    func testDirectoriesAreNotSearched() async throws {
        try write("needle/inside.txt", "nothing\n")

        let run = await search("needle")

        XCTAssertTrue(
            run.isEmpty,
            "a directory whose name matches is not a file with a match"
        )
    }

    // MARK: - Counting and caps

    func testConsideredAndScannedAreCountedApart() async throws {
        try write("text.txt", "nothing\n")
        try writeBytes("bin.dat", [1, 2, 0, 3])

        let run = await search("needle")

        XCTAssertEqual(run.filesConsidered, 2)
        XCTAssertEqual(
            run.filesScanned, 1, "the binary was offered but never read"
        )
    }

    func testThePerFileCapReportsItself() async throws {
        try write("many.txt", String(repeating: "needle\n", count: 50))

        let run = await search(
            "needle",
            limits: FileSearchEngine.Limits(matchesPerFile: 5)
        )

        XCTAssertEqual(run.files.first?.matchCount, 5)
        XCTAssertEqual(run.files.first?.wasTruncated, true)
        XCTAssertEqual(run.truncation, .fileCap(5))
    }

    func testTheTotalCapReportsItself() async throws {
        for name in ["a", "b", "c", "d"] {
            try write("\(name).txt", String(repeating: "needle\n", count: 5))
        }

        let run = await search(
            "needle",
            limits: FileSearchEngine.Limits(
                totalMatches: 7, matchesPerFile: 50
            )
        )

        XCTAssertEqual(run.truncation, .matchCap(7))
        XCTAssertLessThan(
            run.files.count, 4, "it stopped before every file was included"
        )
    }

    func testAnUncappedRunReportsNoTruncation() async throws {
        try write("a.txt", "needle\n")

        let run = await search("needle")

        XCTAssertNil(run.truncation)
        XCTAssertEqual(run.files.first?.wasTruncated, false)
    }

    // MARK: - Cancellation

    func testCancellingWhileListingDeliversNothing() async throws {
        try write("a.txt", "needle\n")
        var made: FileListing?
        engine.makeListing = {
            let listing = FileListing(root: $0)
            made = listing
            return listing
        }
        var delivered = 0
        var progress: [FileSearchEngine.Progress] = []
        engine.search(
            query: query("needle"),
            root: root,
            onProgress: { progress.append($0) },
            onFinished: { _ in delivered += 1 }
        )
        let listing = try XCTUnwrap(made)
        XCTAssertEqual(listing.reading, .top, "still listing")
        let reported = progress.count

        let rested = rested(listing)
        engine.cancel()
        XCTAssertFalse(engine.isSearching)
        await fulfillment(of: [rested], timeout: ChildWait.limit)
        // A read of files started by the listing resting would be here.
        await engine.task?.value

        XCTAssertEqual(delivered, 0)
        XCTAssertEqual(progress.count, reported)
    }

    func testCancellingWhileFilesAreReadDeliversNothing() async throws {
        for i in 0..<200 {
            try write("f\(i).txt", "needle\n")
        }
        var delivered = 0
        var reading: Task<Void, Never>?
        let cancelled = expectation(description: "cancelled while reading")

        engine.search(
            query: query("needle"),
            root: root,
            onProgress: { [weak self] progress in
                guard case .reading = progress else { return }
                reading = self?.engine.task
                self?.engine.cancel()
                cancelled.fulfill()
            },
            onFinished: { _ in delivered += 1 }
        )
        await fulfillment(of: [cancelled], timeout: ChildWait.limit)
        let stopped = try XCTUnwrap(reading)
        await stopped.value

        XCTAssertEqual(
            delivered, 0, "a cancelled run must not land on its caller"
        )
    }

    func testASecondSearchSupersedesTheFirst() async throws {
        try write("a.txt", "alpha\n")
        try write("b.txt", "beta\n")

        // Held, or the superseded listing is dropped and never rests.
        var made: [FileListing] = []
        engine.makeListing = {
            let listing = FileListing(root: $0)
            made.append(listing)
            return listing
        }
        var landed: [String] = []
        var resting: [XCTestExpectation] = []
        var reads: [Task<Void, Never>] = []
        func run(_ text: String) throws {
            engine.search(
                query: query(text),
                root: root,
                onFinished: { landed.append($0.query.text) }
            )
            resting.append(
                rested(try XCTUnwrap(made.last)) { [unowned self] in
                    if let read = engine.task { reads.append(read) }
                })
        }

        try run("alpha")
        try run("beta")
        await fulfillment(of: resting, timeout: ChildWait.limit)
        for read in reads { await read.value }

        XCTAssertEqual(
            landed, ["beta"],
            "the superseded query must not land after the newer one"
        )
    }
}
