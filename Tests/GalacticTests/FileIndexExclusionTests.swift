import CoreServices
import XCTest

@testable import Galactic

/// What the stream is told not to report, and what it drops before reading:
/// every path an event named cost an `lstat` before the skip list ran.
@MainActor
final class FileIndexExclusionTests: FileIndexIsolatedTestCase {

    private let pureRoot = "/Users/someone"

    private func triage(
        _ paths: [String], flags: Int = kFSEventStreamEventFlagItemCreated,
        exclusions: [String] = [], skipList: Set<String> = []
    ) -> FileIndexWatcher.Triage {
        FileIndexWatcher.triage(
            paths: paths,
            flags: Array(repeating: FSEventStreamEventFlags(flags), count: paths.count),
            canonicalRoot: pureRoot, exclusions: exclusions, skipList: skipList
        )
    }

    // MARK: - Dropped before the lstat

    func testAnEventInsideAnExclusionIsDropped() {
        let excluded = "\(pureRoot)/Library"
        let sorted = triage(
            [excluded, "\(excluded)/Caches/x.db", "\(pureRoot)/projects/a.swift"],
            exclusions: [excluded]
        )
        XCTAssertEqual(sorted.touched, ["\(pureRoot)/projects/a.swift"])
    }

    /// A sibling whose name merely begins with an excluded folder's is not in it.
    func testASiblingSharingAPrefixIsKept() {
        let path = "\(pureRoot)/Library-notes/a.md"
        XCTAssertEqual(
            triage([path], exclusions: ["\(pureRoot)/Library"]).touched, [path]
        )
    }

    func testAnEventBeneathASkippedDirectoryIsDropped() {
        let sorted = triage(
            ["\(pureRoot)/app/.build/debug/main.o", "\(pureRoot)/app/main.swift"],
            skipList: [".build"]
        )
        XCTAssertEqual(sorted.touched, ["\(pureRoot)/app/main.swift"])
    }

    /// The walk's rule, not a looser one: a file named like a skipped folder
    /// is still a file.
    func testAFileNamedLikeASkippedDirectoryIsKept() {
        let path = "\(pureRoot)/src/build"
        XCTAssertEqual(triage([path], skipList: ["build"]).touched, [path])
    }

    /// A rewalk request is never filtered: it names what was lost, not a file.
    func testARescanIsKeptWhateverItNames() {
        let sorted = triage(
            ["\(pureRoot)/Library/x", "\(pureRoot)/app/.build"],
            flags: kFSEventStreamEventFlagMustScanSubDirs,
            exclusions: ["\(pureRoot)/Library"], skipList: [".build"]
        )
        XCTAssertEqual(
            sorted.rescan, ["\(pureRoot)/Library/x", "\(pureRoot)/app/.build"]
        )
    }

    // MARK: - Which folders the stream is told about

    private var indexHome: URL!
    private var home: URL!

    override func tearDown() async throws {
        if indexHome != nil {
            await FileCorpusStore.shared.forgetAll()
            await FileIndexRefreshSweep.shared.stop()
            unsetenv("GALACTIC_HOME")
            try? FileManager.default.removeItem(at: indexHome)
            try? FileManager.default.removeItem(at: home)
        }
        try await super.tearDown()
    }

    /// A temporary home, with its dot folder a link elsewhere under it.
    private func makeHome() throws {
        indexHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-exclusion-index-\(UUID().uuidString)")
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-exclusion-home-\(UUID().uuidString)")
        setenv("GALACTIC_HOME", indexHome.path, 1)
        for relative in [
            "Library/Caches", ".galactic", "projects/app",
            "sync/agent/session-env", "sync/agent/file-history", "sync/agent/projects",
        ] {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent(relative),
                withIntermediateDirectories: true
            )
        }
        try Data("x".utf8).write(to: home.appendingPathComponent("projects/app/a.swift"))
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent(".claude"),
            withDestinationURL: home.appendingPathComponent("sync/agent")
        )
    }

    private var canonicalHome: String { FilePaths.canonical(home) }

    func testTheDefaultsFollowTheLinkedDotFolder() throws {
        try makeHome()
        let resolved = FilePaths.canonical(home.appendingPathComponent("sync/agent"))
        XCTAssertEqual(
            FileCorpusStore.defaultWatchExclusions(home: home.path),
            [
                home.path + "/Library", home.path + "/.galactic",
                resolved + "/session-env", resolved + "/file-history",
                resolved + "/projects",
            ]
        )
    }

    func testOnlyFoldersStrictlyUnderTheRootAreKeptCanonically() throws {
        try makeHome()
        let kept = FileCorpusStore.streamExclusions(
            [
                home.path, home.path + "/Library", "/private/etc",
                home.path + "/Library", home.path + "/.galactic",
            ],
            underCanonicalRoot: canonicalHome
        )
        XCTAssertEqual(kept, [canonicalHome + "/Library", canonicalHome + "/.galactic"])
    }

    /// A folder not made yet still counts, resolved through the part that
    /// exists: a temporary home is itself reached through a link.
    func testAFolderNotMadeYetIsResolvedThroughItsParent() throws {
        try makeHome()
        XCTAssertEqual(
            FileCorpusStore.streamExclusions(
                [home.path + "/later/deeper"], underCanonicalRoot: canonicalHome
            ),
            [canonicalHome + "/later/deeper"]
        )
    }

    func testNoMoreThanTheStreamTakesAreKept() throws {
        try makeHome()
        let candidates = (0..<12).map { home.path + "/f\($0)" }
        let kept = FileCorpusStore.streamExclusions(
            candidates, underCanonicalRoot: canonicalHome
        )
        XCTAssertEqual(kept.count, FileIndexWatcher.maxExclusions)
        XCTAssertEqual(kept.first, canonicalHome + "/f0")
        XCTAssertEqual(kept.last, canonicalHome + "/f7")
    }

    private func indexHomeAsRoot(skipping skipList: Set<String>? = []) async {
        await FileCorpusStore.shared.forgetAll()
        FileIndexPaths.prepare()
        await withCheckedContinuation { continuation in
            var resumed = false
            FileCorpusStore.shared.startIndexing(
                root: home, skipping: skipList,
                onFinished: {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume()
                }
            )
        }
    }

    /// The defaults built from a home, handed to a stream on that home: every
    /// one applies, and the stream takes them.
    func testAWatchedHomeStreamIsGivenItsExclusions() async throws {
        try makeHome()
        FileCorpusStore.watchesForChanges = true
        FileCorpusStore.watchExclusions = FileCorpusStore.defaultWatchExclusions(
            home: home.path
        ) + ["/private/etc"]
        await indexHomeAsRoot()

        let watcher = await FileCorpusStore.shared.watcher(forCanonicalRoot: canonicalHome)
        let resolved = canonicalHome + "/sync/agent"
        XCTAssertEqual(
            watcher?.exclusions,
            [
                canonicalHome + "/Library", canonicalHome + "/.galactic",
                resolved + "/session-env", resolved + "/file-history",
                resolved + "/projects",
            ]
        )
        XCTAssertEqual(watcher?.exclusionsAccepted, true, "the stream refused the list")
    }

    // MARK: - The skip list reaches the watcher

    func testTheWatcherFiltersByTheRootsSkipList() async throws {
        try makeHome()
        FileCorpusStore.watchesForChanges = true
        await indexHomeAsRoot(skipping: [".build"])

        let watcher = await FileCorpusStore.shared.watcher(forCanonicalRoot: canonicalHome)
        XCTAssertEqual(watcher?.currentSkipList(), [".build"])
    }

    /// A name skipped after the stream started applies from the next resolve,
    /// as it does for the overlay.
    func testALaterSkipListReachesARunningWatcher() async throws {
        try makeHome()
        FileCorpusStore.watchesForChanges = true
        await indexHomeAsRoot(skipping: nil)
        let watcher = await FileCorpusStore.shared.watcher(forCanonicalRoot: canonicalHome)
        XCTAssertEqual(watcher?.currentSkipList().contains("generated_later"), false)

        try XCTUnwrap(FileIndexCatalog()).setSkipListEntry(
            name: "generated_later", skipped: true
        )
        _ = await FileCorpusStore.shared.effectiveSkipList(forCanonicalRoot: canonicalHome)

        XCTAssertEqual(watcher?.currentSkipList().contains("generated_later"), true)
    }
}
