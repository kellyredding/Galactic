import XCTest

@testable import Galactic

/// The host's active folders, rechecked on a tick without the stream.
///
/// Stream delivery was measured 12 to 16 s late at the median and up to 406 s,
/// and some changes never arrive, so a folder an agent works in is rechecked.
@MainActor
final class FileIndexReconcilerTests: FileIndexIsolatedTestCase {

    private var home: URL!
    private var root: URL!

    override func setUp() async throws {
        try await super.setUp()
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-reconcile-home-\(UUID().uuidString)")
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-reconcile-root-\(UUID().uuidString)")
        setenv("GALACTIC_HOME", home.path, 1)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true
        )
        await FileIndexReconciler.shared.stop()
        await FileCorpusStore.shared.forgetAll()
        FileIndexPaths.prepare()
    }

    override func tearDown() async throws {
        await FileIndexReconciler.shared.stop()
        await FileCorpusStore.shared.forgetAll()
        await FileIndexRefreshSweep.shared.stop()
        unsetenv("GALACTIC_HOME")
        try? FileManager.default.removeItem(at: home)
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private var canonical: String { FilePaths.canonical(root) }

    private func touch(_ relative: String) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("x".utf8).write(to: url)
    }

    /// Dated well before the walk, so a first pass leaves them alone.
    private func backdate(_ relatives: [String]) throws {
        let old = Date(timeIntervalSinceNow: -7_200)
        for relative in relatives {
            try FileManager.default.setAttributes(
                [.modificationDate: old],
                ofItemAtPath: root.appendingPathComponent(relative).path
            )
        }
    }

    private func index(_ url: URL, skipping skipList: Set<String> = []) async {
        await withCheckedContinuation { continuation in
            var resumed = false
            FileCorpusStore.shared.startIndexing(
                root: url, skipping: skipList,
                onFinished: {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume()
                }
            )
        }
    }

    /// Spelled as the host would, through the temporary folder's link.
    private func written(_ relative: String) -> String {
        root.appendingPathComponent(relative).path
    }

    private func activate(_ relatives: [String]) async {
        await FileCorpusStore.shared.setActiveFoldersNow(relatives.map(written))
    }

    private func found(_ query: String) -> [String] {
        FilePickerRanking.matches(
            FileIndexSnapshot.shared.slices(forCanonicalRoot: canonical),
            query: query, relativeTo: canonical
        ).map(\.relativePath)
    }

    @discardableResult
    private func tick(
        statSeconds: TimeInterval = FileIndexReconciler.statSecondsPerTick,
        maxStats: Int = .max,
        maxListings: Int = FileIndexReconciler.maxListingsPerTick
    ) async -> FileIndexReconciler.Pass {
        await FileIndexReconciler.shared.tick(
            statSeconds: statSeconds, maxStats: maxStats, maxListings: maxListings
        )
    }

    // MARK: - Changes the stream never sent

    func testAFileCreatedInAnActiveFolderIsFoundAfterATick() async throws {
        try touch("app/a.swift")
        try backdate(["app"])
        await index(root)
        await activate(["app"])
        let settled = await tick()
        XCTAssertEqual(settled.listed, [])
        try touch("app/fresh_thing.swift")

        let pass = await tick()

        XCTAssertEqual(pass.listed, [canonical + "/app"])
        XCTAssertEqual(found("freshthing"), ["app/fresh_thing.swift"])
    }

    /// A round that fits the time budget is whole each tick, so a file in any
    /// directory, however deep or quiet, is found on the next one.
    func testANewFileAnywhereIsFoundWithinOneTickWhenTheRoundFits() async throws {
        let deep = ["app", "app/a", "app/a/b", "app/a/b/c", "app/z", "app/z/y"]
        for directory in deep.dropFirst() { try touch("\(directory)/seed.swift") }
        try backdate(deep)
        await index(root)
        await activate(["app"])
        let settled = await tick()
        XCTAssertEqual(settled.stated, deep.count)
        XCTAssertEqual(settled.carried, 0, "the round did not fit one tick")
        try touch("app/a/b/c/deep_thing.swift")

        let pass = await tick()

        XCTAssertEqual(pass.built, deep.count)
        XCTAssertEqual(pass.listed, [canonical + "/app/a/b/c"])
        XCTAssertEqual(found("deepthing"), ["app/a/b/c/deep_thing.swift"])
    }

    func testARemovedFileDisappears() async throws {
        try touch("app/gone_thing.swift")
        try touch("app/kept.swift")
        try backdate(["app"])
        await index(root)
        await activate(["app"])
        await tick()
        try FileManager.default.removeItem(
            at: root.appendingPathComponent("app/gone_thing.swift")
        )

        let pass = await tick()

        XCTAssertEqual(pass.removed, 1)
        XCTAssertEqual(found("gonething"), [])
        XCTAssertEqual(found("kept"), ["app/kept.swift"])
    }

    /// A directory changed around its shard's walk may hold what the walk
    /// missed, so the first pass lists it.
    func testTheFirstPassListsADirectoryChangedSinceItsWalk() async throws {
        try touch("app/a.swift")
        await index(root)
        await activate(["app"])
        try touch("app/late_thing.swift")

        let pass = await tick()

        XCTAssertEqual(pass.listed, [canonical + "/app"])
        XCTAssertEqual(found("latething"), ["app/late_thing.swift"])
    }

    func testAnUnchangedDirectoryIsNotListed() async throws {
        try touch("app/a.swift")
        try touch("app/sub/b.swift")
        try touch("app/other/c.swift")
        try backdate(["app", "app/sub", "app/other"])
        await index(root)
        await activate(["app"])

        let first = await tick()
        XCTAssertEqual(first.stated, 3)
        XCTAssertEqual(first.listed, [], "a directory older than its walk was listed")

        try touch("app/sub/new.swift")
        let second = await tick()
        XCTAssertEqual(second.listed, [canonical + "/app/sub"])
    }

    /// `c-x` sorts between `c` and `c/`, so jumping over `c`'s contents from
    /// `c` itself would lose its siblings and report them created.
    func testASiblingSortingInsideADirectorysRangeIsStillHeld() async throws {
        try touch("app/c/inner.swift")
        try touch("app/c-x.swift")
        try touch("app/c.txt")
        try touch("app/d.swift")
        await index(root)
        await activate(["app"])

        let pass = await tick()

        XCTAssertTrue(pass.listed.contains(canonical + "/app"))
        XCTAssertEqual(pass.created, 0)
        XCTAssertEqual(pass.removed, 0)
    }

    // MARK: - Limits

    func testTheListingCapCarriesWorkOver() async throws {
        for name in ["one", "two", "three"] { try touch("app/\(name)/seed.swift") }
        try backdate(["app", "app/one", "app/two", "app/three"])
        await index(root)
        await activate(["app"])
        await tick()
        for name in ["one", "two", "three"] { try touch("app/\(name)/new_\(name).swift") }

        let first = await tick(maxListings: 1)
        XCTAssertEqual(first.listed.count, 1)
        XCTAssertEqual(first.carried, 2)
        let second = await tick(maxListings: 1)
        let third = await tick(maxListings: 1)

        XCTAssertEqual(
            Set(first.listed + second.listed + third.listed),
            Set(["one", "two", "three"].map { canonical + "/app/" + $0 })
        )
        XCTAssertEqual(found("newone"), ["app/one/new_one.swift"])
        XCTAssertEqual(found("newthree"), ["app/three/new_three.swift"])
    }

    func testTheStatCapCarriesWorkOver() async throws {
        for name in ["one", "two"] { try touch("app/\(name)/seed.swift") }
        try backdate(["app", "app/one", "app/two"])
        await index(root)
        await activate(["app"])

        let first = await tick(maxStats: 1)
        XCTAssertEqual(first.stated, 1)
        XCTAssertEqual(first.carried, 2)
        let second = await tick(maxStats: 2)
        XCTAssertEqual(second.stated, 2)
        XCTAssertEqual(second.carried, 0)
    }

    /// A spent budget still states one directory, so a round always moves.
    func testTheTimeBudgetCarriesWorkOver() async throws {
        for name in ["one", "two"] { try touch("app/\(name)/seed.swift") }
        try backdate(["app", "app/one", "app/two"])
        await index(root)
        await activate(["app"])

        let first = await tick(statSeconds: 0)
        XCTAssertEqual(first.stated, 1)
        XCTAssertEqual(first.carried, 2)
        let second = await tick(statSeconds: 0)
        XCTAssertEqual(second.built, 0, "the round was rebuilt before it finished")
        XCTAssertEqual(second.carried, 1)
        let third = await tick()
        XCTAssertEqual(third.stated, 1)
        XCTAssertEqual(third.carried, 0)
    }

    /// A folder named while a round is under way goes ahead of the round.
    func testANewActiveFolderIsStatedOnTheNextTick() async throws {
        for name in ["a", "b", "c"] { try touch("one/\(name)/seed.swift") }
        try touch("two/seed.swift")
        try backdate(["one", "one/a", "one/b", "one/c", "two"])
        await index(root)
        await activate(["one"])
        let first = await tick(maxStats: 1)
        XCTAssertEqual(first.carried, 3)
        await activate(["one", "two"])
        try touch("two/arrived_thing.swift")

        let pass = await tick(maxStats: 1)

        XCTAssertEqual(pass.built, 1)
        XCTAssertEqual(pass.listed, [canonical + "/two"])
        XCTAssertEqual(found("arrivedthing"), ["two/arrived_thing.swift"])
    }

    /// A directory found changed is stated every pass, not once a round.
    func testARecentlyChangedDirectoryIsStatedAheadOfACarriedRound() async throws {
        for name in ["a", "b", "c"] { try touch("app/\(name)/seed.swift") }
        try backdate(["app", "app/a", "app/b", "app/c"])
        await index(root)
        await activate(["app"])
        await tick()
        try touch("app/b/first.swift")
        let changed = await tick()
        XCTAssertEqual(changed.listed, [canonical + "/app/b"])
        let carrying = await tick(maxStats: 2)
        XCTAssertEqual(carrying.recent, 1)
        XCTAssertEqual(carrying.carried, 3)
        try touch("app/b/second_thing.swift")

        let pass = await tick(maxStats: 1)

        XCTAssertEqual(pass.built, 0)
        XCTAssertEqual(pass.listed, [canonical + "/app/b"])
        XCTAssertEqual(found("secondthing"), ["app/b/second_thing.swift"])
    }

    // MARK: - Which folders are rechecked

    func testAFolderOutsideEveryHeldRootIsIgnored() async throws {
        try touch("app/a.swift")
        await index(root)
        let outside = home.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        await FileCorpusStore.shared.setActiveFoldersNow([outside.path, "relative/folder"])

        let pass = await tick()

        XCTAssertEqual(pass.stated, 0)
    }

    /// A root's top is the whole index for it, which is the sweep's job.
    func testARootsTopIsNotRechecked() async throws {
        try touch("app/a.swift")
        await index(root)
        await FileCorpusStore.shared.setActiveFoldersNow([root.path])

        let pass = await tick()

        XCTAssertEqual(pass.stated, 0)
    }

    func testTheSkipListHolds() async throws {
        try touch("app/a.swift")
        await index(root, skipping: [".build"])
        await activate(["app", "app/.build"])
        try touch("app/.build/out.o")
        try touch("app/kept.swift")

        let pass = await tick()

        XCTAssertEqual(pass.stated, 1, "a skipped folder was rechecked")
        let overlay = await FileCorpusStore.shared.overlayByShard(
            forCanonicalRoot: canonical
        )
        XCTAssertEqual(overlay, ["app": 1])
    }

    func testAnExcludedFolderIsIgnored() async throws {
        try touch("app/a.swift")
        try touch("scratch/old.md")
        FileCorpusStore.watchExclusions = [written("scratch")]
        await index(root)
        await activate(["scratch"])
        try touch("scratch/new.md")

        let pass = await tick()

        XCTAssertEqual(pass.stated, 0)
    }

    /// Calls hop separately, so the later call wins whichever lands first.
    func testTheLaterCallWins() async throws {
        let earlier = FileIndexReconciler.nextCall()
        let later = FileIndexReconciler.nextCall()
        await FileCorpusStore.shared.setActiveFoldersNow([written("new")], call: later)
        await FileCorpusStore.shared.setActiveFoldersNow([written("old")], call: earlier)

        let folders = await FileIndexReconciler.shared.activeFolders
        XCTAssertEqual(folders, [canonical + "/new"])
    }

    // MARK: - A skipped launch replay

    func testASkippedReplayRechecksTheActiveFoldersAtOnce() async throws {
        try touch("one/a.swift")
        await index(root)
        let current = FileIndexWatcher.currentEventID()
        let limit = FileIndexWatcher.replayEventLimit
        guard current > limit + 1_000 else {
            throw XCTSkip("this machine's event ids have not passed the limit yet")
        }
        let catalog = try XCTUnwrap(FileIndexCatalog())
        let uuid = FileIndexWatcher.volumeUUID(for: canonical)
        for shard in catalog.shards(forRoot: canonical) {
            catalog.record(
                root: canonical, name: shard.name, generation: shard.generation,
                entryCount: shard.entryCount, eventsUUID: uuid,
                eventsID: current - limit - 1_000
            )
        }
        await activate(["one"])
        try touch("one/while_away.swift")

        await FileCorpusStore.shared.forgetAll()
        FileCorpusStore.watchesForChanges = true
        await index(root)
        await FileCorpusStore.shared.quiesce()

        XCTAssertEqual(found("whileaway"), ["one/while_away.swift"])
    }
}
