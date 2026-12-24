import CoreServices
import XCTest

@testable import Galactic

/// Keeping the index true after the walk: files appearing, disappearing, being
/// renamed, and the sweep that catches whatever the file system did not
/// tell us about.
@MainActor
final class FileIndexLiveTests: FileIndexIsolatedTestCase {

    private var home: URL!
    private var root: URL!

    override func setUp() async throws {
        try await super.setUp()
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-live-home-\(UUID().uuidString)")
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-live-root-\(UUID().uuidString)")
        setenv("GALACTIC_HOME", home.path, 1)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true
        )
        await FileCorpusStore.shared.forgetAll()
        FileIndexPaths.prepare()
    }

    override func tearDown() async throws {
        await FileCorpusStore.shared.forgetAll()
        await FileIndexRefreshSweep.shared.stop()
        unsetenv("GALACTIC_HOME")
        try? FileManager.default.removeItem(at: home)
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    @discardableResult
    private func touch(_ relative: String) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("x".utf8).write(to: url)
        return url
    }

    private var canonical: String { FilePaths.canonical(root) }

    private func indexRoot(skipping skipList: Set<String> = []) async {
        await withCheckedContinuation { continuation in
            var resumed = false
            FileCorpusStore.shared.startIndexing(
                root: root, skipping: skipList,
                onFinished: {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume()
                }
            )
        }
    }

    private func found(_ query: String) -> [String] {
        let slices = FileIndexSnapshot.shared.slices(forCanonicalRoot: canonical)
        return FileMatcher.matches(in: slices, query: query, limit: 50)
            .map { slices[$0.slice].corpus.relativePath(at: $0.index) }
    }

    // MARK: - The walk, and then not walking again

    func testIndexingARootFindsItsFiles() async throws {
        try touch("src/user_model.rb")
        try touch("docs/readme.md")
        await indexRoot()

        XCTAssertEqual(found("usermodel"), ["src/user_model.rb"])
        XCTAssertEqual(found("readme"), ["docs/readme.md"])
    }

    /// The point of persisting: a second process (here, a second store) finds
    /// the index already built and walks nothing.
    func testASecondStoreMapsTheIndexInsteadOfWalking() async throws {
        try touch("src/one.swift")
        try touch("src/two.swift")
        await indexRoot()
        let before = FileIndexSnapshot.shared.indexedCount(forCanonicalRoot: canonical)

        let catalog = try XCTUnwrap(FileIndexCatalog())
        let generations = catalog.shards(forRoot: canonical)
            .map { "\($0.name):\($0.generation)" }.sorted()

        await FileCorpusStore.shared.forgetAll()
        await indexRoot()

        XCTAssertEqual(
            FileIndexSnapshot.shared.indexedCount(forCanonicalRoot: canonical), before
        )
        XCTAssertEqual(
            catalog.shards(forRoot: canonical)
                .map { "\($0.name):\($0.generation)" }.sorted(),
            generations,
            "a shard was rewritten, so the second load walked instead of mapping"
        )
    }

    // MARK: - Live updates

    func testACreatedFileBecomesFindableWithoutAWalk() async throws {
        try touch("src/existing.swift")
        await indexRoot()
        XCTAssertTrue(found("brandnew").isEmpty)

        let created = try touch("src/brand_new_file.swift")
        await FileCorpusStore.shared.noteCreated([created.path], canonicalRoot: canonical)

        XCTAssertEqual(found("brandnew"), ["src/brand_new_file.swift"])
    }

    func testADeletedFileStopsBeingFound() async throws {
        let doomed = try touch("src/doomed.swift")
        try touch("src/keeper.swift")
        await indexRoot()
        XCTAssertEqual(found("doomed"), ["src/doomed.swift"])

        try FileManager.default.removeItem(at: doomed)
        await FileCorpusStore.shared.noteRemoved([doomed.path], canonicalRoot: canonical)

        XCTAssertTrue(found("doomed").isEmpty, "a deleted file is still offered")
        XCTAssertEqual(found("keeper"), ["src/keeper.swift"], "its neighbour went too")
    }

    /// A rename is the case that catches a design that trusts event flags: it
    /// arrives as one path that no longer exists and one that now does.
    func testARenamedFileMovesInTheIndex() async throws {
        let before = try touch("src/before_name.swift")
        await indexRoot()
        XCTAssertEqual(found("beforename"), ["src/before_name.swift"])

        let after = root.appendingPathComponent("src/after_name.swift")
        try FileManager.default.moveItem(at: before, to: after)
        await FileCorpusStore.shared.apply(
            touched: [before.path, after.path], rescan: [],
            canonicalRoot: canonical
        )

        XCTAssertTrue(found("beforename").isEmpty, "the old name still resolves")
        XCTAssertEqual(found("aftername"), ["src/after_name.swift"])
    }

    func testARecreatedFileIsFoundAgain() async throws {
        let path = try touch("src/flapping.swift")
        await indexRoot()

        try FileManager.default.removeItem(at: path)
        await FileCorpusStore.shared.apply(
            touched: [path.path], rescan: [], canonicalRoot: canonical
        )
        XCTAssertTrue(found("flapping").isEmpty)

        try Data("x".utf8).write(to: path)
        await FileCorpusStore.shared.apply(
            touched: [path.path], rescan: [], canonicalRoot: canonical
        )
        XCTAssertEqual(found("flapping"), ["src/flapping.swift"])
    }

    // MARK: - The sweep

    /// The backstop. A file created while nothing was watching is invisible
    /// until the shard it belongs to is walked again — which is exactly what
    /// the sweep is for, so this proves it recovers rather than waiting an
    /// hour to find out.
    func testTheSweepPicksUpAChangeNothingReported() async throws {
        try touch("src/original.swift")
        await indexRoot()

        // Created behind the index's back: no event, no notification.
        try touch("src/unreported.swift")
        XCTAssertTrue(found("unreported").isEmpty, "the fixture proved nothing")

        FileIndexRefreshSweep.targetAge = 0
        defer { FileIndexRefreshSweep.targetAge = 3_600 }
        await FileIndexRefreshSweep.shared.add(canonicalRoot: canonical)

        var refreshed: Set<String> = []
        for _ in 0..<8 {
            if let shard = await FileIndexRefreshSweep.shared.tick() {
                refreshed.insert(shard)
            }
            if !found("unreported").isEmpty { break }
        }

        XCTAssertEqual(
            found("unreported"), ["src/unreported.swift"],
            "the sweep never reached the stale shard; it refreshed \(refreshed)"
        )
    }

    /// A rewalk must fold the overlay in rather than leaving it to be applied
    /// twice — a file recorded as added and then found by the walk would
    /// otherwise appear once from each.
    func testARefreshAbsorbsTheOverlayWithoutDuplicating() async throws {
        try touch("src/first.swift")
        await indexRoot()

        let created = try touch("src/second.swift")
        await FileCorpusStore.shared.noteCreated([created.path], canonicalRoot: canonical)
        XCTAssertEqual(found("second"), ["src/second.swift"])

        FileIndexRefreshSweep.targetAge = 0
        defer { FileIndexRefreshSweep.targetAge = 3_600 }
        await FileIndexRefreshSweep.shared.add(canonicalRoot: canonical)
        for _ in 0..<8 { _ = await FileIndexRefreshSweep.shared.tick() }

        XCTAssertEqual(
            found("second"), ["src/second.swift"],
            "the file is listed twice, or lost, after being folded in"
        )
    }

    // MARK: - End to end

    /// The real thing: a live FSEvents stream, a real file, no manual
    /// notification. Slow by nature — and on some machines the file-change
    /// service delivers nothing to anyone for minutes — so a plain stream of
    /// our own is the control: the index is only at fault when that one heard.
    func testFileSystemEventsUpdateTheIndexOnTheirOwn() async throws {
        try requireLiveFileEvents()
        // The subject of this one test, so it asks for the watcher the rest of
        // the suite is deliberately without.
        FileCorpusStore.watchesForChanges = true
        try touch("src/seed.swift")
        await indexRoot()
        XCTAssertTrue(found("watched").isEmpty)

        let control = FileEventsControl(
            watching: canonical + "/src/watched_by_events.swift"
        )
        guard control.start(root: canonical) else {
            return XCTFail("the control stream did not start")
        }
        defer { control.stop() }

        try touch("src/watched_by_events.swift")
        guard
            try await awaitIndex(
                after: "created file", controlSawAt: { control.createdAt },
                until: { !found("watched").isEmpty }
            )
        else { return }

        let created = root.appendingPathComponent("src/watched_by_events.swift")
        try FileManager.default.removeItem(at: created)
        try await awaitIndex(
            after: "removal", controlSawAt: { control.removedAt },
            until: { found("watched").isEmpty }
        )
    }

    /// The tests that need the machine's real file-change service run only when
    /// asked for:
    /// `bin/clean-env GALACTIC_LIVE_TESTS=1 swift test --filter FileIndexLiveTests`.
    private func requireLiveFileEvents() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["GALACTIC_LIVE_TESTS"] == "1",
            "needs the real file-change service; set GALACTIC_LIVE_TESTS=1 to run"
        )
    }

    /// How long the file-change service gets to tell a plain stream anything.
    private static let serviceWindow: TimeInterval = 60
    /// How long the index gets once the plain stream has been told; the watcher
    /// batches at two seconds.
    private static let indexGrace: TimeInterval = 6

    /// Waits for the index and the control, each on its own condition. Skips
    /// when the control never heard, fails when it heard and the index did not.
    @discardableResult
    private func awaitIndex(
        after what: String, controlSawAt: () -> Date?, until reached: () -> Bool
    ) async throws -> Bool {
        let started = Date()
        while !reached() {
            if let heard = controlSawAt() {
                if Date().timeIntervalSince(heard) > Self.indexGrace {
                    XCTFail(
                        "the file-change service delivered the \(what) to a plain stream, "
                            + "and the index did not follow within \(Self.indexGrace) s"
                    )
                    return false
                }
            } else if Date().timeIntervalSince(started) > Self.serviceWindow {
                throw XCTSkip(
                    "the machine's file-change service (FSEvents) didn't deliver the "
                        + "\(what)'s event to a plain stream within \(Self.serviceWindow) s; "
                        + "the index can't be judged"
                )
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        if let heard = controlSawAt() {
            print(
                "file-events control heard the \(what) "
                    + "\(heard.timeIntervalSince(started)) s after it was made"
            )
        }
        return true
    }

    /// Deferred, so a burst lands as one group, and short enough to leave the
    /// ten-second poll above most of its time for the service's own delay.
    func testTheStreamDefersAndItsLatencyFitsTheLivePoll() {
        for flags in [FileIndexWatcher.liveFlags, FileIndexWatcher.historyFlags] {
            XCTAssertEqual(
                flags & FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer), 0,
                "the first event after a quiet spell is delivered alone"
            )
        }
        XCTAssertNotEqual(
            FileIndexWatcher.historyFlags
                & FSEventStreamCreateFlags(kFSEventStreamCreateFlagFullHistory), 0,
            "a replay can start mid-chunk without full history"
        )
        XCTAssertLessThanOrEqual(FileIndexWatcher.latency, 10.0 / 4)
    }

    /// A watched root's live stream starts from now even when it has history
    /// to replay, so a change waits on no replay to arrive.
    func testTheLiveStreamStartsBesideTheReplay() async throws {
        try requireLiveFileEvents()
        FileCorpusStore.watchesForChanges = true
        try touch("src/seed.swift")
        await indexRoot()
        await FileCorpusStore.shared.forgetAll()
        await indexRoot()

        let watcher = await FileCorpusStore.shared.watcher(forCanonicalRoot: canonical)
        XCTAssertEqual(watcher?.liveStarted, true, "the live stream did not start")
        XCTAssertNotNil(
            watcher?.replayingFrom, "a root walked a moment ago had nothing to replay"
        )
    }
}

extension FileIndexLiveTests {

    /// A directory created after the index was built has no shard of its own,
    /// so its files land in the overlay. If nothing ever adopted it, that
    /// overlay would grow forever — correct results, unbounded memory — since
    /// folding happens when a shard is walked and there was no shard.
    func testANewTopLevelDirectoryEventuallyGetsItsOwnShard() async throws {
        try touch("existing/file.swift")
        await indexRoot()

        let catalog = try XCTUnwrap(FileIndexCatalog())
        XCTAssertNil(
            catalog.shards(forRoot: canonical).first { $0.name == "arrived_later" }
        )

        try touch("arrived_later/deep/file.swift")

        FileIndexRefreshSweep.targetAge = 0
        defer { FileIndexRefreshSweep.targetAge = 3_600 }
        await FileIndexRefreshSweep.shared.add(canonicalRoot: canonical)
        for _ in 0..<10 { _ = await FileIndexRefreshSweep.shared.tick() }

        XCTAssertNotNil(
            catalog.shards(forRoot: canonical).first { $0.name == "arrived_later" },
            "a directory created after indexing never got a shard"
        )
        XCTAssertEqual(
            found("arrivedlaterdeep"), ["arrived_later/deep/file.swift"]
        )
    }
}

extension FileIndexLiveTests {

    /// The file system reports everything, including the trees the walk
    /// refuses to descend into. Without the same filter on this side, one
    /// compile put eleven thousand build artefacts into the overlay on a real
    /// machine — the exact noise the skip list exists to exclude, arriving
    /// through the other door.
    func testEventsInSkippedDirectoriesAreIgnored() async throws {
        try touch("src/real.swift")
        await indexRoot(skipping: [".build"])

        let noise = root.appendingPathComponent(".build/artifacts/object.o")
        try FileManager.default.createDirectory(
            at: noise.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("x".utf8).write(to: noise)

        await FileCorpusStore.shared.noteCreated([noise.path], canonicalRoot: canonical)
        XCTAssertTrue(
            found("object").isEmpty, "a build artefact reached the index"
        )
    }

    func testTheSkipRuleMatchesDirectoriesNotFiles() {
        let skip: Set<String> = ["build", "node_modules"]
        XCTAssertFalse(FileCorpusStore.isIndexable("build/output.o", skipping: skip))
        XCTAssertFalse(
            FileCorpusStore.isIndexable("app/node_modules/pkg/index.js", skipping: skip)
        )
        // A *file* named `build` is still a file — the same distinction the
        // walk makes, and one an earlier reordering of that check broke.
        XCTAssertTrue(FileCorpusStore.isIndexable("src/build", skipping: skip))
        XCTAssertTrue(FileCorpusStore.isIndexable("src/main.swift", skipping: skip))
    }
}

extension FileIndexLiveTests {

    /// Sorted order makes a subtree a contiguous range, which is what is
    /// supposed to make nesting free. Before this, browsing a directory inside
    /// an indexed root walked it again from scratch — on a real machine that
    /// was fifteen seconds to rebuild four hundred thousand entries the index
    /// already held.
    func testASubtreeOfAnIndexedRootIsNotWalkedAgain() async throws {
        try touch("projects/deep/nested/target_file.swift")
        try touch("elsewhere/other.swift")
        await indexRoot()

        let catalog = try XCTUnwrap(FileIndexCatalog())
        let generationsBefore = catalog.shards(forRoot: canonical)
            .map { "\($0.name):\($0.generation)" }.sorted()

        let subroot = root.appendingPathComponent("projects")
        let subCanonical = FilePaths.canonical(subroot)
        await withCheckedContinuation { continuation in
            var done = false
            FileCorpusStore.shared.startIndexing(
                root: subroot, skipping: [],
                onFinished: { if !done { done = true; continuation.resume() } }
            )
        }

        XCTAssertTrue(
            catalog.shards(forRoot: subCanonical).isEmpty,
            "the subtree was indexed as a root of its own"
        )
        XCTAssertEqual(
            catalog.shards(forRoot: canonical)
                .map { "\($0.name):\($0.generation)" }.sorted(),
            generationsBefore,
            "something was rewalked"
        )
    }

    /// And what it finds is scoped to that subtree, with paths shown relative
    /// to it rather than to the root it is actually served from.
    func testBrowsingASubtreeSeesOnlyItAndNamesItCorrectly() async throws {
        try touch("projects/inside/target_file.swift")
        try touch("elsewhere/target_file.swift")
        await indexRoot()

        let subroot = root.appendingPathComponent("projects")
        let subCanonical = FilePaths.canonical(subroot)
        await withCheckedContinuation { continuation in
            var done = false
            FileCorpusStore.shared.startIndexing(
                root: subroot, skipping: [],
                onFinished: { if !done { done = true; continuation.resume() } }
            )
        }

        let slices = FileIndexSnapshot.shared.slices(forCanonicalRoot: subCanonical)
        let rows = FilePickerRanking.matches(
            slices, query: "targetfile", relativeTo: subCanonical
        )
        XCTAssertEqual(
            rows.map(\.relativePath), ["inside/target_file.swift"],
            "the sibling subtree leaked in, or the path is named from the wrong root"
        )
    }

    /// A file created after the subtree was covered is findable while browsing
    /// it.
    ///
    /// What a subtree's scan should read is resolved when the index publishes
    /// rather than when a keystroke asks, because restricting each of the
    /// covering root's shards to the subtree's range is a binary search per
    /// shard and all but one of them answer with nothing. Resolving it early
    /// is only sound while every mutation republishes — so the case to hold
    /// onto is this one, where what changed is the covering root's overlay and
    /// the reader is asking about the subtree.
    func testAFileCreatedAfterCoverageIsFoundWhileBrowsingTheSubtree() async throws {
        try touch("projects/inside/first_file.swift")
        await indexRoot()

        let subroot = root.appendingPathComponent("projects")
        let subCanonical = FilePaths.canonical(subroot)
        await withCheckedContinuation { continuation in
            var done = false
            FileCorpusStore.shared.startIndexing(
                root: subroot, skipping: [],
                onFinished: { if !done { done = true; continuation.resume() } }
            )
        }

        let created = try touch("projects/inside/second_file.swift")
        await FileCorpusStore.shared.noteCreated(
            [created.path], canonicalRoot: canonical
        )

        let slices = FileIndexSnapshot.shared.slices(forCanonicalRoot: subCanonical)
        let rows = FilePickerRanking.matches(
            slices, query: "secondfile", relativeTo: subCanonical
        )
        XCTAssertEqual(
            rows.map(\.relativePath), ["inside/second_file.swift"],
            """
            the subtree was answered from slices resolved before the file \
            arrived, so what a keystroke reads is outliving the publish
            """
        )
    }
}

// MARK: - A dirty mark that must outlive the walk it interrupted

extension FileIndexLiveTests {

    /// A group of dirty shards is cleared without waiting a tick each.
    ///
    /// A minute apart suits staleness, which is a guess. Dirty is not a guess,
    /// and dirty arrives in groups — discarding a stale cursor marks every
    /// shard of a root at once, and waiting a minute per shard leaves results
    /// describing the last walk for as long as the group takes.
    func testADirtyBacklogDrainsWithoutATickEach() async throws {
        // The chain of follow-up passes is the subject here, so this asks for
        // the self-scheduling the rest of the suite is deliberately without.
        FileIndexRefreshSweep.isEnabled = true
        try touch("one/file.swift")
        try touch("two/file.swift")
        try touch("three/file.swift")
        await indexRoot()
        let catalog = try XCTUnwrap(FileIndexCatalog())
        for name in ["one", "two", "three"] {
            catalog.markDirty(root: canonical, name: name)
        }

        await FileIndexRefreshSweep.shared.add(canonicalRoot: canonical)
        _ = await FileIndexRefreshSweep.shared.tick()

        // Waiting on the queued follow-ups, not ticking again ourselves: each
        // walk suspends on real work, so yielding alone does not reach them.
        var stillDirty: [String] = []
        for _ in 0..<40 {
            stillDirty = catalog.shards(forRoot: canonical)
                .filter(\.dirty).map(\.name).sorted()
            if stillDirty.isEmpty { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(
            stillDirty, [],
            "one tick cleared one shard and left the rest for the timer"
        )
    }

    /// Marking is not lease-guarded and publishing clears the flag, so the gap
    /// between a walk starting and its publish landing was a hole: an event
    /// arriving inside it raised a flag the publish erased, and the rewalk it
    /// asked for never happened. The corpus being published cannot contain a
    /// change reported after it was built.
    func testAMarkRaisedDuringAWalkSurvivesThePublish() async throws {
        try touch("subtree/file.swift")
        await indexRoot()
        let catalog = try XCTUnwrap(FileIndexCatalog())

        let walkStarted = Date()
        // The mark lands after the walk began, which is the whole point.
        try await Task.sleep(nanoseconds: 20_000_000)
        catalog.markDirty(root: canonical, name: "subtree")

        catalog.record(
            root: canonical, name: "subtree", generation: 9, entryCount: 1,
            walkStartedAt: walkStarted, eventsUUID: nil, eventsID: nil
        )

        let shard = try XCTUnwrap(
            catalog.shards(forRoot: canonical).first { $0.name == "subtree" }
        )
        XCTAssertTrue(
            shard.dirty,
            "the publish cleared a mark describing a change it cannot contain"
        )
        XCTAssertEqual(
            shard.generation, 9, "the publish itself was supposed to land"
        )
    }

    /// The other half: a mark the walk *has* answered is cleared, or every
    /// rewalk would leave the shard dirty and the sweep would never settle.
    func testAMarkRaisedBeforeAWalkIsClearedByThePublish() async throws {
        try touch("subtree/file.swift")
        await indexRoot()
        let catalog = try XCTUnwrap(FileIndexCatalog())

        catalog.markDirty(root: canonical, name: "subtree")
        try await Task.sleep(nanoseconds: 20_000_000)
        // A walk that began after the mark has seen whatever it reported.
        let walkStarted = Date()

        catalog.record(
            root: canonical, name: "subtree", generation: 9, entryCount: 1,
            walkStartedAt: walkStarted, eventsUUID: nil, eventsID: nil
        )

        let shard = try XCTUnwrap(
            catalog.shards(forRoot: canonical).first { $0.name == "subtree" }
        )
        XCTAssertFalse(
            shard.dirty,
            "an answered mark was kept, so the sweep will rewalk forever"
        )
    }

    /// A mark arriving while the shard is being walked must reach the catalog
    /// even though an earlier mark already set the flag.
    ///
    /// The dedupe exists to keep repeated marks off the main thread, and it is
    /// right to suppress a mark that says nothing new. But a suppressed mark
    /// leaves no timestamp, and the timestamp is what the publish compares
    /// against — so during a walk, suppressing is how a real change gets
    /// answered by a corpus built before it happened.
    func testAMarkIsWrittenAgainWhileTheShardIsBeingWalked() {
        XCTAssertTrue(
            FileCorpusStore.shouldRecordMark(alreadyKnown: false, isWalking: false),
            "a mark nothing knows about must always be recorded"
        )
        XCTAssertFalse(
            FileCorpusStore.shouldRecordMark(alreadyKnown: true, isWalking: false),
            "a repeat with no walk in flight is the case the dedupe exists for"
        )
        XCTAssertTrue(
            FileCorpusStore.shouldRecordMark(alreadyKnown: true, isWalking: true),
            "a repeat during a walk needs a fresh timestamp or the publish clears it"
        )
        XCTAssertTrue(
            FileCorpusStore.shouldRecordMark(alreadyKnown: false, isWalking: true),
            "a new mark during a walk must be recorded"
        )
    }
}

// MARK: - Reuse that does not depend on what was opened first

extension FileIndexLiveTests {

    /// Index a root, then open a subtree of it in a store that has mapped
    /// nothing — the shape of a launch whose first picker names a subdirectory.
    ///
    /// The reuse rule used to consult only what the process had already mapped,
    /// so the answer depended on which root the host happened to open first.
    /// Opening the subtree first found nothing above it and walked the whole
    /// thing again, beside an index on disk that already held every entry.
    func testASubtreeOpenedBeforeItsRootStillReusesTheIndex() async throws {
        try touch("projects/deep/nested/target_file.swift")
        try touch("elsewhere/other.swift")
        await indexRoot()

        let catalog = try XCTUnwrap(FileIndexCatalog())
        let generationsBefore = catalog.shards(forRoot: canonical)
            .map { "\($0.name):\($0.generation)" }.sorted()

        // A new process: the index is on disk, nothing is mapped.
        await FileCorpusStore.shared.forgetAll()

        let subroot = root.appendingPathComponent("projects")
        let subCanonical = FilePaths.canonical(subroot)
        await indexSubtree(subroot)

        XCTAssertTrue(
            catalog.shards(forRoot: subCanonical).isEmpty,
            "the subtree was walked as a root of its own"
        )
        XCTAssertEqual(
            catalog.shards(forRoot: canonical)
                .map { "\($0.name):\($0.generation)" }.sorted(),
            generationsBefore,
            "something was rewalked"
        )
        let rows = FilePickerRanking.matches(
            FileIndexSnapshot.shared.slices(forCanonicalRoot: subCanonical),
            query: "targetfile", relativeTo: subCanonical
        )
        XCTAssertEqual(
            rows.map(\.relativePath), ["deep/nested/target_file.swift"],
            "the subtree is covered but answers nothing"
        )
    }

    /// A subtree that already has an index of its own gives it up once a wider
    /// root is answering for it. Nothing sweeps a root served from above, so
    /// rows left behind would age without bound while staying the nearest — and
    /// therefore preferred — match for everything beneath them.
    func testASubtreeIndexOfItsOwnIsRetiredOnceARootCoversIt() async throws {
        try touch("projects/deep/target_file.swift")
        let subroot = root.appendingPathComponent("projects")
        let subCanonical = FilePaths.canonical(subroot)

        // The duplicate: the subtree indexed alone, then the root above it.
        await indexSubtree(subroot)
        let catalog = try XCTUnwrap(FileIndexCatalog())
        XCTAssertFalse(
            catalog.shards(forRoot: subCanonical).isEmpty,
            "the subtree never got an index of its own, so there is nothing to retire"
        )
        await indexRoot()

        await FileCorpusStore.shared.forgetAll()
        await indexSubtree(subroot)

        XCTAssertTrue(
            catalog.shards(forRoot: subCanonical).isEmpty,
            "the redundant shards outlived the root that replaced them"
        )
        XCTAssertFalse(
            catalog.roots().contains(subCanonical),
            "the retired root is still a candidate to serve its own subtree"
        )
    }

    /// Containment is not coverage. A root that skips the subtree contains its
    /// path and holds none of its entries, and serving from it would answer
    /// every query with nothing — so the subtree keeps its own index.
    func testARootThatSkipsTheSubtreeDoesNotCoverIt() async throws {
        try touch("projects/deep/target_file.swift")
        try touch("elsewhere/other.swift")
        let subroot = root.appendingPathComponent("projects")
        let subCanonical = FilePaths.canonical(subroot)

        await indexSubtree(subroot)
        await indexRoot(skipping: ["projects"])

        await FileCorpusStore.shared.forgetAll()
        await indexSubtree(subroot)

        let catalog = try XCTUnwrap(FileIndexCatalog())
        XCTAssertFalse(
            catalog.shards(forRoot: subCanonical).isEmpty,
            "the only index holding the subtree was discarded"
        )
        let rows = FilePickerRanking.matches(
            FileIndexSnapshot.shared.slices(forCanonicalRoot: subCanonical),
            query: "targetfile", relativeTo: subCanonical
        )
        XCTAssertEqual(
            rows.map(\.relativePath), ["deep/target_file.swift"],
            "the subtree is served by a root that skipped it"
        )
    }

    /// The same retirement, reached the other way: the wider root is already
    /// mapped when the subtree is opened. Left only on the disk-lookup path,
    /// stale rows would survive every launch that happened to open the wider
    /// root first, and still be the nearest match for anything below them.
    func testARedundantSubtreeIndexIsRetiredWhenItsRootIsAlreadyMapped()
        async throws
    {
        try touch("projects/deep/target_file.swift")
        let subroot = root.appendingPathComponent("projects")
        let subCanonical = FilePaths.canonical(subroot)

        await indexSubtree(subroot)
        let catalog = try XCTUnwrap(FileIndexCatalog())
        XCTAssertFalse(
            catalog.shards(forRoot: subCanonical).isEmpty,
            "nothing to retire, so the test proves nothing"
        )

        // A new process that maps the wider root before the subtree is asked
        // for — the ordering the disk lookup never sees.
        await FileCorpusStore.shared.forgetAll()
        await indexRoot()
        await indexSubtree(subroot)

        XCTAssertTrue(
            catalog.shards(forRoot: subCanonical).isEmpty,
            "the redundant shards survive whenever the root is mapped first"
        )
        XCTAssertFalse(
            catalog.roots().contains(subCanonical),
            "the retired root is still a candidate"
        )
    }

    private func indexSubtree(_ subroot: URL) async {
        await withCheckedContinuation { continuation in
            var resumed = false
            FileCorpusStore.shared.startIndexing(
                root: subroot, skipping: [],
                onFinished: {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume()
                }
            )
        }
    }
}

extension FileIndexLiveTests {

    /// A directory going away takes everything under it, and the file system
    /// says nothing about the children — they never changed. Clearing one bit
    /// for the directory itself would leave every path beneath it resolving to
    /// a file that is gone.
    func testRemovingADirectoryEventuallyClearsItsChildren() async throws {
        try touch("doomed_dir/inner/leaf_file.swift")
        try touch("keeper/other.swift")
        await indexRoot()
        XCTAssertEqual(
            found("leaffile"), ["doomed_dir/inner/leaf_file.swift"],
            "precondition: the child was indexed"
        )

        let directory = root.appendingPathComponent("doomed_dir")
        try FileManager.default.removeItem(at: directory)
        // Only the directory is reported, which is what the file system does.
        await FileCorpusStore.shared.noteRemoved([directory.path], canonicalRoot: canonical)

        FileIndexRefreshSweep.targetAge = 0
        defer { FileIndexRefreshSweep.targetAge = 3_600 }
        await FileIndexRefreshSweep.shared.add(canonicalRoot: canonical)
        for _ in 0..<10 {
            _ = await FileIndexRefreshSweep.shared.tick()
            if found("leaffile").isEmpty { break }
        }

        XCTAssertTrue(
            found("leaffile").isEmpty,
            "a child of a removed directory still resolves"
        )
        XCTAssertEqual(
            found("other"), ["keeper/other.swift"], "an unrelated subtree was harmed"
        )
    }

    /// A deleted folder used to cost a rewalk of its whole top-level shard —
    /// 605,869 entries and 26 s for one folder under `~/projects` — and agents
    /// deleting folders kept that shard walking back to back. The subtree is one
    /// contiguous range of a sorted corpus, so it is hidden where it stands.
    func testRemovingADirectoryHidesItsChildrenWithoutARewalk() async throws {
        try touch("top/gone/inner/leafgone.swift")
        try touch("top/gone-keeper/keepdash.swift")
        try touch("top/gone0/keepzero.swift")
        await indexRoot()

        let directory = root.appendingPathComponent("top/gone")
        try FileManager.default.removeItem(at: directory)
        await FileCorpusStore.shared.noteRemoved([directory.path], canonicalRoot: canonical)

        XCTAssertTrue(found("leafgone").isEmpty, "a child of a removed directory still resolves")
        XCTAssertEqual(found("keepdash"), ["top/gone-keeper/keepdash.swift"])
        XCTAssertEqual(found("keepzero"), ["top/gone0/keepzero.swift"])
        let catalog = try XCTUnwrap(FileIndexCatalog())
        XCTAssertEqual(
            catalog.shards(forRoot: canonical).first { $0.name == "top" }?.dirty, false,
            "the removal still asked for a rewalk"
        )
    }

    func testRemovingADirectoryDropsItsOverlayEntries() async throws {
        try touch("top/seed.swift")
        await indexRoot()

        let fresh = try touch("top/fresh/overlayonly.swift")
        await FileCorpusStore.shared.noteCreated(
            [fresh.deletingLastPathComponent().path, fresh.path], canonicalRoot: canonical
        )
        await FileCorpusStore.shared.quiesce()
        XCTAssertEqual(found("overlayonly"), ["top/fresh/overlayonly.swift"])

        let directory = root.appendingPathComponent("top/fresh")
        try FileManager.default.removeItem(at: directory)
        await FileCorpusStore.shared.noteRemoved([directory.path], canonicalRoot: canonical)

        XCTAssertTrue(found("overlayonly").isEmpty, "an overlay entry outlived its directory")
    }

    /// A rename arrives as one path gone and one path new, and the contents of
    /// the new one generate no events of their own.
    func testAFolderRenamedWithinTheRootMovesItsChildren() async throws {
        try touch("top/oldname/deep/renamedleaf.swift")
        await indexRoot()

        let before = root.appendingPathComponent("top/oldname")
        let after = root.appendingPathComponent("top/newname")
        try FileManager.default.moveItem(at: before, to: after)
        await FileCorpusStore.shared.apply(
            touched: [before.path, after.path], rescan: [], canonicalRoot: canonical
        )
        await FileCorpusStore.shared.quiesce()

        XCTAssertEqual(found("renamedleaf"), ["top/newname/deep/renamedleaf.swift"])
    }

    /// What `git checkout` does to a folder a branch deleted.
    func testAFolderRestoredAfterRemovalIsFoundAgain() async throws {
        try touch("top/restored/comeback.swift")
        await indexRoot()

        let directory = root.appendingPathComponent("top/restored")
        try FileManager.default.removeItem(at: directory)
        await FileCorpusStore.shared.apply(
            touched: [directory.path], rescan: [], canonicalRoot: canonical
        )
        XCTAssertTrue(found("comeback").isEmpty)

        try touch("top/restored/comeback.swift")
        await FileCorpusStore.shared.apply(
            touched: [directory.path], rescan: [], canonicalRoot: canonical
        )
        await FileCorpusStore.shared.quiesce()

        XCTAssertEqual(found("comeback"), ["top/restored/comeback.swift"])
    }

    /// The file system names a directory whenever anything inside it changes.
    /// Taking that as a new directory walked 35,320 entries of an unchanged
    /// tree, twice in a minute, on the store's own executor.
    func testAnEventForADirectoryAlreadyIndexedAdoptsNothing() async throws {
        try touch("top/settled/first.swift")
        await indexRoot()

        let directory = root.appendingPathComponent("top/settled")
        try touch("top/settled/second.swift")
        await FileCorpusStore.shared.apply(
            touched: [directory.path, directory.appendingPathComponent("second.swift").path],
            rescan: [], canonicalRoot: canonical
        )
        await FileCorpusStore.shared.quiesce()
        FileIndexLog.shared.drain()

        let adoptions = FileIndexLog.shared.tail(200).filter { $0.contains("[adopt]") }
        XCTAssertTrue(adoptions.isEmpty, "a known directory was adopted: \(adoptions)")
        XCTAssertEqual(found("second"), ["top/settled/second.swift"])
    }

    func testAFolderMovedInFromOutsideIsAdopted() async throws {
        try touch("top/seed.swift")
        await indexRoot()

        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-live-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: outside.appendingPathComponent("nested"), withIntermediateDirectories: true
        )
        try Data("x".utf8).write(to: outside.appendingPathComponent("nested/arrivedleaf.swift"))
        let arrived = root.appendingPathComponent("top/arrived")
        try FileManager.default.moveItem(at: outside, to: arrived)
        await FileCorpusStore.shared.apply(
            touched: [arrived.path], rescan: [], canonicalRoot: canonical
        )
        await FileCorpusStore.shared.quiesce()

        XCTAssertEqual(found("arrivedleaf"), ["top/arrived/nested/arrivedleaf.swift"])
    }

    /// The overlay used to be bounded only by time — it drained when the
    /// sweep reached a shard, an hour away at the earliest — so an active
    /// hour grew it without limit while every batch of events re-encoded the
    /// whole thing. Size has to provoke compaction too.
    func testALargeOverlayMarksItsShardForRewalk() async throws {
        try touch("busy/seed.swift")
        await indexRoot()

        let catalog = try XCTUnwrap(FileIndexCatalog())
        XCTAssertFalse(
            catalog.shards(forRoot: canonical).first { $0.name == "busy" }?.dirty
                ?? true,
            "precondition: the shard starts clean"
        )

        var created: [String] = []
        for index in 0..<(FileCorpusStore.overlayCompactionThreshold + 10) {
            let url = root.appendingPathComponent("busy/generated_\(index).swift")
            try Data("x".utf8).write(to: url)
            created.append(url.path)
        }
        await FileCorpusStore.shared.noteCreated(created, canonicalRoot: canonical)

        XCTAssertTrue(
            catalog.shards(forRoot: canonical).first { $0.name == "busy" }?.dirty
                ?? false,
            "the overlay passed the threshold and nothing asked for a rewalk"
        )
    }

    /// `pending=306` with no attribution cannot answer "where is it coming
    /// from", which is the only question worth asking of that number.
    func testTheOverlayCanSayWhichSubtreeItIsAccumulatingIn() async throws {
        try touch("alpha/seed.swift")
        try touch("beta/seed.swift")
        await indexRoot()

        var created: [String] = []
        for index in 0..<5 {
            let url = root.appendingPathComponent("alpha/new_\(index).swift")
            try Data("x".utf8).write(to: url)
            created.append(url.path)
        }
        let single = root.appendingPathComponent("beta/new.swift")
        try Data("x".utf8).write(to: single)
        created.append(single.path)
        await FileCorpusStore.shared.noteCreated(created, canonicalRoot: canonical)

        let breakdown = await FileCorpusStore.shared.overlayByShard(
            forCanonicalRoot: canonical
        )
        XCTAssertEqual(breakdown["alpha"], 5)
        XCTAssertEqual(breakdown["beta"], 1)
    }
}

extension FileIndexLiveTests {

    /// Marking a subtree dirty is idempotent, and during build churn the same
    /// one is marked over and over. Each repetition used to cost a database
    /// write and a log line on the main thread — dozens a second, which is
    /// what a beach ball looks like from the inside.
    func testRepeatedDirtyMarksCostNothingAfterTheFirst() async throws {
        try touch("churn/seed.swift")
        await indexRoot()

        let target = root.appendingPathComponent("churn/whatever").path
        for _ in 0..<50 {
            await FileCorpusStore.shared.markSubtreeDirty(
                target, canonicalRoot: canonical, reason: "test"
            )
        }
        FileIndexLog.shared.drain()

        let marks = FileIndexLog.shared.tail(200)
            .filter { $0.contains("event=marked-dirty") && $0.contains("reason=test") }
        XCTAssertEqual(
            marks.count, 1,
            "fifty identical marks produced \(marks.count) writes"
        )
    }

    /// And once the shard has actually been walked, a fresh mark is allowed
    /// through again — otherwise the first dirty flag of the process would be
    /// the last one it ever recorded.
    func testADirtyMarkIsAllowedAgainAfterTheRewalk() async throws {
        try touch("churn/seed.swift")
        await indexRoot()

        let target = root.appendingPathComponent("churn/whatever").path
        await FileCorpusStore.shared.markSubtreeDirty(
            target, canonicalRoot: canonical, reason: "first"
        )

        FileIndexRefreshSweep.targetAge = 0
        defer { FileIndexRefreshSweep.targetAge = 3_600 }
        await FileIndexRefreshSweep.shared.add(canonicalRoot: canonical)
        for _ in 0..<10 { _ = await FileIndexRefreshSweep.shared.tick() }

        await FileCorpusStore.shared.markSubtreeDirty(
            target, canonicalRoot: canonical, reason: "second"
        )
        FileIndexLog.shared.drain()

        XCTAssertTrue(
            FileIndexLog.shared.tail(400).contains { $0.contains("reason=second") },
            "the shard was rewalked but a later mark was still suppressed"
        )
    }
}

extension FileIndexLiveTests {

    /// The watcher classifies paths on its own queue and hands over the answers,
    /// so the store must trust what it was told rather than asking again.
    ///
    /// Proved by describing a path that does not exist on disk: a store that
    /// still stats would find nothing and drop it, and one that uses what it was
    /// given indexes it. That distinction is worth 213 ms of `stat` per nine
    /// hundred paths, which is what it cost on the main actor before.
    func testACarriedAppearanceIsTrustedWithoutRestatting() async throws {
        try touch("src/real.swift")
        await indexRoot()

        let imaginary = root.appendingPathComponent("src/never_written.swift")
        await FileCorpusStore.shared.noteCreated(
            [
                FileCorpusStore.Appearance(
                    path: imaginary.path, modified: Date(), isDirectory: false
                )
            ],
            canonicalRoot: canonical
        )

        XCTAssertEqual(
            found("neverwritten"), ["src/never_written.swift"],
            "the store re-statted instead of trusting the classification"
        )
    }

    /// And the classification itself: existence decides, which is what makes a
    /// rename fall out as one path leaving and another arriving.
    func testClassifySplitsByWhatStillExists() throws {
        let present = try touch("src/here.swift")
        let absent = root.appendingPathComponent("src/gone.swift")

        let classified = FileCorpusStore.classify([present.path, absent.path])

        XCTAssertEqual(classified.created.map(\.path), [present.path])
        XCTAssertEqual(classified.removed, [absent.path])
        XCTAssertNotNil(classified.created.first?.modified)
        XCTAssertEqual(classified.created.first?.isDirectory, false)
    }

    func testClassifyReportsDirectoriesAsSuch() throws {
        _ = try touch("adir/inner.swift")
        let directory = root.appendingPathComponent("adir")
        let classified = FileCorpusStore.classify([directory.path])
        XCTAssertEqual(classified.created.first?.isDirectory, true)
    }
}

/// A plain since-now stream on a root, noting when it is told about one path.
/// It runs beside the index's own watcher, so a test can tell the file-change
/// service not delivering from the index not listening.
private final class FileEventsControl: @unchecked Sendable {

    private let path: String
    private let queue = DispatchQueue(label: "galactic.test.file-events-control")
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var created: Date?
    private var removed: Date?

    init(watching path: String) { self.path = path }

    /// When any event first named the path, and when one first said it was
    /// removed.
    var createdAt: Date? { lock.withLock { created } }
    var removedAt: Date? { lock.withLock { removed } }

    func start(root: String) -> Bool {
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        guard
            let made = FSEventStreamCreate(
                kCFAllocatorDefault, Self.callback, &context, [root] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                FSEventStreamCreateFlags(
                    kFSEventStreamCreateFlagUseCFTypes
                        | kFSEventStreamCreateFlagFileEvents
                )
            )
        else { return false }
        FSEventStreamSetDispatchQueue(made, queue)
        stream = made
        return FSEventStreamStart(made)
    }

    func stop() {
        guard let made = stream else { return }
        stream = nil
        FSEventStreamStop(made)
        FSEventStreamInvalidate(made)
        FSEventStreamRelease(made)
        // A callback already running finishes before this object can go.
        queue.sync {}
    }

    private static let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        guard let info else { return }
        Unmanaged<FileEventsControl>.fromOpaque(info).takeUnretainedValue()
            .record(count: count, paths: paths, flags: flags)
    }

    private func record(
        count: Int, paths: UnsafeMutableRawPointer,
        flags: UnsafePointer<FSEventStreamEventFlags>
    ) {
        let list = unsafeBitCast(paths, to: NSArray.self)
        let now = Date()
        for index in 0..<count {
            guard let name = list[index] as? String, name == path else { continue }
            lock.withLock {
                if created == nil { created = now }
                if removed == nil,
                    flags[index] & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved) != 0
                {
                    removed = now
                }
            }
        }
    }
}
