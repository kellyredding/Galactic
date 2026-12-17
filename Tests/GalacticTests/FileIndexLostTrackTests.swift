import CoreServices
import XCTest

@testable import Galactic

/// Every flag that says the file system lost track asks for a rewalk.
///
/// Only must-scan-subdirs was read, so a dropped flag arriving on its own, or a
/// wrapped event counter, was taken as an ordinary change to one path.
@MainActor
final class FileIndexLostTrackTests: FileIndexIsolatedTestCase {

    private let pureRoot = "/Users/someone"

    private func flag(_ value: Int) -> FSEventStreamEventFlags {
        FSEventStreamEventFlags(value)
    }

    private func triage(_ path: String, _ flags: FSEventStreamEventFlags)
        -> FileIndexWatcher.Triage
    {
        FileIndexWatcher.triage(
            paths: [path], flags: [flags], canonicalRoot: pureRoot
        )
    }

    func testMustScanSubDirsRescansThatSubtree() {
        let path = "\(pureRoot)/projects/app"
        let sorted = triage(path, flag(kFSEventStreamEventFlagMustScanSubDirs))
        XCTAssertEqual(sorted.rescan, [path])
        XCTAssertTrue(sorted.touched.isEmpty)
    }

    func testUserDroppedRescans() {
        let path = "\(pureRoot)/projects/app"
        XCTAssertEqual(triage(path, flag(kFSEventStreamEventFlagUserDropped)).rescan, [path])
        XCTAssertEqual(
            triage(
                path,
                flag(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagMustScanSubDirs)
            ).rescan,
            [path]
        )
    }

    func testKernelDroppedRescans() {
        let path = "\(pureRoot)/projects/app"
        XCTAssertEqual(triage(path, flag(kFSEventStreamEventFlagKernelDropped)).rescan, [path])
        XCTAssertTrue(triage(path, flag(kFSEventStreamEventFlagKernelDropped)).touched.isEmpty)
    }

    /// The header says a dropped event's path may be "/", which is outside the
    /// root, so the root as a whole is what has to be rewalked.
    func testADroppedEventNamingSlashRescansTheWholeRoot() {
        let sorted = triage(
            "/", flag(kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagMustScanSubDirs)
        )
        XCTAssertEqual(sorted.rescan, [pureRoot])
    }

    func testWrappedEventIdsRescanTheWholeRoot() {
        let sorted = triage(
            "\(pureRoot)/projects/app", flag(kFSEventStreamEventFlagEventIdsWrapped)
        )
        XCTAssertEqual(sorted.rescan, [pureRoot])
        XCTAssertTrue(sorted.touched.isEmpty)
    }

    func testAnOrdinaryEventIsTouchedNotRescanned() {
        let path = "\(pureRoot)/projects/app/file.swift"
        let sorted = triage(path, flag(kFSEventStreamEventFlagItemCreated))
        XCTAssertEqual(sorted.touched, [path])
        XCTAssertTrue(sorted.rescan.isEmpty)
    }

    // MARK: - What a rescan of the root marks

    private var home: URL!
    private var root: URL!
    private var canonical: String { FilePaths.canonical(root) }

    private func prepareIndex() async throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-lost-home-\(UUID().uuidString)")
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-lost-root-\(UUID().uuidString)")
        setenv("GALACTIC_HOME", home.path, 1)
        for relative in ["one/a.swift", "two/b.swift", "top.swift"] {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data("x".utf8).write(to: url)
        }
        await FileCorpusStore.shared.forgetAll()
        FileIndexPaths.prepare()
        await withCheckedContinuation { continuation in
            var resumed = false
            FileCorpusStore.shared.startIndexing(
                root: root, skipping: [],
                onFinished: {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume()
                }
            )
        }
    }

    override func tearDown() async throws {
        if home != nil {
            await FileCorpusStore.shared.forgetAll()
            await FileIndexRefreshSweep.shared.stop()
            unsetenv("GALACTIC_HOME")
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: root)
        }
        try await super.tearDown()
    }

    func testARescanOfTheRootMarksEveryShard() async throws {
        try await prepareIndex()
        await FileCorpusStore.shared.apply(
            created: [], removed: [], rescan: [canonical], canonicalRoot: canonical
        )
        let catalog = try XCTUnwrap(FileIndexCatalog())
        let shards = catalog.shards(forRoot: canonical)
        XCTAssertFalse(shards.isEmpty)
        XCTAssertEqual(
            shards.filter { !$0.dirty }.map(\.name), [],
            "a lost-track event for the whole root left shards clean"
        )
    }

    func testARescanOfASubtreeMarksOnlyItsShard() async throws {
        try await prepareIndex()
        await FileCorpusStore.shared.apply(
            created: [], removed: [],
            rescan: [canonical + "/one/deep"], canonicalRoot: canonical
        )
        let catalog = try XCTUnwrap(FileIndexCatalog())
        let dirty = catalog.shards(forRoot: canonical).filter(\.dirty).map(\.name)
        XCTAssertEqual(dirty, ["one"])
    }
}
