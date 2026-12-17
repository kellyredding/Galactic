import XCTest

@testable import Galactic

/// Paths the host says it just wrote, applied without waiting for the stream.
///
/// Stream delivery was measured 12 to 16 s late at the median and up to 406 s,
/// so a file an agent has just made was missing from the picker for that long
/// although the host knew about it at once.
@MainActor
final class FileIndexPathsChangedTests: FileIndexIsolatedTestCase {

    private var home: URL!
    private var root: URL!

    override func setUp() async throws {
        try await super.setUp()
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-written-home-\(UUID().uuidString)")
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-written-root-\(UUID().uuidString)")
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

    private var canonical: String { FilePaths.canonical(root) }

    private func touch(_ relative: String) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("x".utf8).write(to: url)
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

    /// Spelled as the host would, through the temporary folder's link, so
    /// the store has to resolve it.
    private func written(_ relative: String) -> String {
        root.appendingPathComponent(relative).path
    }

    private func found(_ query: String) -> [String] {
        FilePickerRanking.matches(
            FileIndexSnapshot.shared.slices(forCanonicalRoot: canonical),
            query: query, relativeTo: canonical
        ).map(\.relativePath)
    }

    // MARK: - Written and removed

    func testAWrittenFileIsFoundAtOnce() async throws {
        try touch("app/a.swift")
        await index(root)
        try touch("app/fresh_thing.swift")

        await FileCorpusStore.shared.pathsChangedNow([written("app/fresh_thing.swift")])

        XCTAssertEqual(found("freshthing"), ["app/fresh_thing.swift"])
    }

    /// A path the host names that is no longer there was removed.
    func testAMissingPathCountsAsRemoved() async throws {
        try touch("app/gone_thing.swift")
        await index(root)
        XCTAssertEqual(found("gonething"), ["app/gone_thing.swift"])
        try FileManager.default.removeItem(
            at: root.appendingPathComponent("app/gone_thing.swift")
        )

        await FileCorpusStore.shared.pathsChangedNow([written("app/gone_thing.swift")])

        XCTAssertEqual(found("gonething"), [])
    }

    /// A file whose folder went with it: the folder no longer resolves, and
    /// the path is still placed through what exists.
    func testAPathWhoseFolderIsGoneIsStillPlaced() async throws {
        try touch("app/brief/note_thing.md")
        await index(root)
        try FileManager.default.removeItem(at: root.appendingPathComponent("app/brief"))

        await FileCorpusStore.shared.pathsChangedNow([written("app/brief/note_thing.md")])

        XCTAssertEqual(found("notething"), [])
    }

    // MARK: - Where a path is filed

    func testAPathUnderNoHeldRootIsIgnored() async throws {
        try touch("app/a.swift")
        await index(root)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let outside = home.appendingPathComponent("elsewhere.swift")
        try Data("x".utf8).write(to: outside)

        await FileCorpusStore.shared.pathsChangedNow([outside.path, "relative/path.swift"])

        let pending = await FileCorpusStore.shared.pendingOverlayCount(
            forCanonicalRoot: canonical
        )
        XCTAssertEqual(pending, 0)
    }

    /// A root inside another, both held: the nearer one takes the path, as
    /// the nearer one answers for it.
    func testTheLongestHeldRootTakesThePath() async throws {
        try touch("inner/a.swift")
        try touch("b.swift")
        let inner = root.appendingPathComponent("inner")
        await index(inner)
        await index(root)
        try touch("inner/new_thing.swift")

        await FileCorpusStore.shared.pathsChangedNow([written("inner/new_thing.swift")])

        let store = FileCorpusStore.shared
        let nearer = await store.pendingOverlayCount(
            forCanonicalRoot: FilePaths.canonical(inner)
        )
        let wider = await store.pendingOverlayCount(forCanonicalRoot: canonical)
        XCTAssertEqual(nearer, 1)
        XCTAssertEqual(wider, 0)
    }

    // MARK: - The stream's filters apply

    func testAPathUnderASkippedFolderIsDropped() async throws {
        try touch("app/a.swift")
        await index(root, skipping: [".build"])
        try touch("app/.build/out.o")

        await FileCorpusStore.shared.pathsChangedNow([written("app/.build/out.o")])

        let pending = await FileCorpusStore.shared.pendingOverlayCount(
            forCanonicalRoot: canonical
        )
        XCTAssertEqual(pending, 0)
    }

    /// Excluded from the stream, so excluded here: the host's door is not a
    /// way round it.
    func testAPathInAnExcludedFolderIsDropped() async throws {
        try touch("app/a.swift")
        try touch("scratch/old.md")
        FileCorpusStore.watchExclusions = [root.appendingPathComponent("scratch").path]
        await index(root)
        try touch("scratch/new.md")
        try touch("app/kept.swift")

        await FileCorpusStore.shared.pathsChangedNow(
            [written("scratch/new.md"), written("app/kept.swift")]
        )

        let overlay = await FileCorpusStore.shared.overlayByShard(
            forCanonicalRoot: canonical
        )
        XCTAssertEqual(overlay, ["app": 1])
    }

    // MARK: - The canonical spelling

    func testTheFolderIsResolvedAndTheNameKept() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let link = home.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        XCTAssertEqual(
            FileCorpusStore.canonicalEntry(link.path + "/a.swift"),
            canonical + "/a.swift"
        )
        XCTAssertEqual(
            FileCorpusStore.canonicalEntry(home.path + "/link"),
            FilePaths.canonical(home) + "/link",
            "a link named by the host is the link, not its target"
        )
        XCTAssertNil(FileCorpusStore.canonicalEntry("relative/a.swift"))
        XCTAssertNil(FileCorpusStore.canonicalEntry("/"))
    }
}
