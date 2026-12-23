import AppKit
import XCTest

@testable import Galactic

/// What the picker resolves when, and what it borrows while it is up.
///
/// The focus and Escape machinery is shared with the cheat sheet and the inbox,
/// so the assertions that matter here are the ones only this modal has: that the
/// root is asked for and read at open time, that an empty query is answered
/// from the host's history without waiting for the read, and that a query which
/// is a path is not treated as a filter.
@MainActor
final class FilePickerPresenterTests: XCTestCase {

    private var dir: URL!
    private var siblings: [URL] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        // `captureFocus` reads `NSApp`, which is nil until something asks for
        // the shared application.
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picker-presenter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        for sibling in siblings { try? FileManager.default.removeItem(at: sibling) }
        siblings = []
        try super.tearDownWithError()
    }

    /// A root that is genuinely elsewhere, rather than inside `dir`.
    private func sibling(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("picker-sibling-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true
        )
        siblings.append(url)
        return url
    }

    // MARK: - Opening and closing

    func testToggleOpensThenCloses() {
        let p = FilePickerPresenter()

        p.toggle()
        XCTAssertTrue(p.isPresented)

        p.toggle()
        XCTAssertFalse(p.isPresented)
    }

    func testTheEscapeMonitorLivesExactlyAsLongAsThePicker() {
        let p = FilePickerPresenter()
        XCTAssertNil(p.focus.escapeMonitor)

        p.present()
        XCTAssertNotNil(p.focus.escapeMonitor)

        p.dismiss()
        XCTAssertNil(p.focus.escapeMonitor)
    }

    /// Every open starts clean. A query left over from last time would filter a
    /// tree the reader has since changed.
    func testEachOpenStartsWithAnEmptyQuery() {
        let p = FilePickerPresenter()
        p.present()
        p.query = "leftover"
        p.dismiss()

        p.present()

        XCTAssertEqual(p.query, "")
        XCTAssertEqual(p.selectedIndex, 0)
    }

    /// Asked each time, so a root the host has moved since is picked up without
    /// this caching one.
    func testTheRootIsAskedForOnEveryOpen() {
        let p = FilePickerPresenter()
        var asked = 0
        p.rootProvider = { [dir] in
            asked += 1
            return dir
        }

        p.present()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(p.root, dir)

        p.dismiss()
        p.present()
        XCTAssertEqual(asked, 2)
    }

    func testAHostWithNoRootOpensAndSaysSo() {
        let p = FilePickerPresenter()

        p.present()

        XCTAssertTrue(p.isPresented)
        XCTAssertNil(p.root)
        XCTAssertTrue(p.rows.isEmpty)
    }

    // MARK: - The empty query

    /// Answered from the host's own history, before the read. Making a reader
    /// wait for a folder to be read before they can reopen the file they just
    /// closed would be a wait for nothing.
    func testAnEmptyQueryIsAnsweredWithoutWaitingForTheRead() {
        let p = FilePickerPresenter()
        p.rootProvider = { [dir] in dir }
        var stack = ClosedTabStack()
        stack.push(url: dir.appendingPathComponent("closed.rb"), row: 0)
        p.closedProvider = { stack.entries }
        p.recentProvider = { [self.dir.appendingPathComponent("recent.rb")] }

        p.present()

        XCTAssertEqual(p.rows.map(\.relativePath), ["closed.rb", "recent.rb"])
        XCTAssertEqual(p.rows.map(\.source), [.closed, .recent])
    }

    // MARK: - Selection

    func testSelectionClampsAtBothEnds() {
        let p = FilePickerPresenter()
        p.rootProvider = { [dir] in dir }
        var stack = ClosedTabStack()
        for i in 0..<3 {
            stack.push(url: dir.appendingPathComponent("f\(i).rb"), row: 0)
        }
        p.closedProvider = { stack.entries }
        p.present()

        p.moveSelection(by: -1)
        XCTAssertEqual(p.selectedIndex, 0, "no wrap at the top")

        p.moveSelection(by: 99)
        XCTAssertEqual(p.selectedIndex, 2, "and none at the bottom")
    }

    func testSelectionIsHarmlessWithNothingListed() {
        let p = FilePickerPresenter()
        p.present()

        p.moveSelection(by: 1)

        XCTAssertEqual(p.selectedIndex, 0)
    }

    // MARK: - Choosing

    func testOpeningARowDismissesThenHandsOverTheURL() {
        let p = FilePickerPresenter()
        var opened: [URL] = []
        var presentedWhenOpened: Bool?
        p.onOpen = { url in
            opened.append(url)
            presentedWhenOpened = p.isPresented
        }
        p.present()

        let row = FilePickerItem(
            url: dir.appendingPathComponent("a.rb"),
            relativePath: "a.rb", source: .matched
        )
        p.open(row)

        XCTAssertEqual(opened.map(\.lastPathComponent), ["a.rb"])
        XCTAssertEqual(
            presentedWhenOpened, false,
            "dismissed first, so a host opening synchronously need not think "
                + "about ordering"
        )
    }

    func testCommittingWithNothingListedOpensNothing() {
        let p = FilePickerPresenter()
        var opened = 0
        p.onOpen = { _ in opened += 1 }
        p.present()

        p.commit()

        XCTAssertEqual(opened, 0)
    }

    // MARK: - Re-rooting

    func testCommittingAPathThatDoesNotExistDoesNothing() {
        let p = FilePickerPresenter()
        p.rootProvider = { [dir] in dir }
        var changed = 0
        p.onChangeRoot = { _ in changed += 1 }
        p.present()

        p.query = "/definitely/not/here"
        p.commit()

        XCTAssertEqual(changed, 0)
    }

    /// A path being typed is not a filter, so no file answers it — and
    /// the file rows go **at once**, before the directory is read.
    ///
    /// Reading a directory takes long enough to see, and what is showing while
    /// it happens belongs to the previous query: under a half-typed path that
    /// is a list of files, which is precisely what this mode exists not to
    /// show. Clearing after the read would flash the wrong answer.
    func testAPathQueryClearsTheFileRowsBeforeReadingAnything() {
        let p = FilePickerPresenter()
        p.rootProvider = { [dir] in dir }
        var stack = ClosedTabStack()
        stack.push(url: dir.appendingPathComponent("closed.rb"), row: 0)
        p.closedProvider = { stack.entries }
        p.present()
        XCTAssertFalse(p.rows.isEmpty, "precondition: the empty list showed")

        p.query = "~/"

        XCTAssertTrue(
            p.rows.isEmpty, "the file rows are gone synchronously"
        )
    }

    // MARK: - The focus note

    func testTheNoteOutlivesDismissForTheViewToActOn() {
        let p = FilePickerPresenter()
        p.present()
        let responder = NSResponder()
        p.focus.priorResponder = responder

        p.dismiss()

        XCTAssertTrue(p.focus.priorResponder === responder)
    }

    func testRestoringReleasesTheNote() {
        let p = FilePickerPresenter()
        p.present()
        p.focus.priorResponder = NSResponder()

        p.restoreFocus()

        XCTAssertNil(p.focus.priorResponder)
    }

    // MARK: - Standing down

    func testTheKeyboardClaimFollowsPresentation() {
        let p = FilePickerPresenter.shared
        defer { p.dismiss() }

        XCTAssertFalse(FilePickerPresenter.isClaimingKeyboard)

        p.present()

        XCTAssertTrue(FilePickerPresenter.isClaimingKeyboard)
    }

    /// Registered in the one place every other monitor consults, which is what
    /// makes a new modal stand down everywhere at once.
    func testTheModalRegisterSeesAnOpenPicker() {
        let p = FilePickerPresenter.shared
        defer { p.dismiss() }

        XCTAssertFalse(GalacticModals.isClaimingKeyboard)

        p.present()

        XCTAssertTrue(GalacticModals.isClaimingKeyboard)
    }

    // MARK: - Reading the folder

    private func waitForReading(_ presenter: FilePickerPresenter) async {
        await settleAsync("the folder to be read", on: presenter) {
            presenter.readCount > 0 && !presenter.isReading
        }
    }

    @discardableResult
    private func write(_ name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("x".utf8).write(to: url)
        return url
    }

    func testAFileMadeSinceTheLastOpenIsFoundOnTheNextOne() async throws {
        try write("a.swift")
        let presenter = FilePickerPresenter()
        presenter.rootProvider = { self.dir }
        presenter.present()
        await waitForReading(presenter)
        presenter.dismiss()

        try write("later_file.swift")
        presenter.present()
        presenter.query = "laterfile"

        await settleAsync("the new file to be listed", on: presenter) {
            presenter.rows.map(\.relativePath) == ["later_file.swift"]
        }
    }

    func testAQueryIsAnsweredOnTheNextOpen() async throws {
        try write("user_model.swift")
        let presenter = FilePickerPresenter()
        presenter.rootProvider = { self.dir }
        presenter.present()
        await waitForReading(presenter)
        presenter.dismiss()

        presenter.present()
        presenter.query = "usermodel"
        // The filter ranks off the main actor and publishes when it lands.
        await settleAsync("the filter to land", on: presenter) {
            !presenter.rows.isEmpty
        }

        XCTAssertEqual(
            presenter.rows.map(\.relativePath), ["user_model.swift"]
        )
    }

    // MARK: - Searching deeper

    /// The list the last `stoppedShort` picker is reading.
    private weak var latestListing: FileListing?

    /// A picker whose reads stop at the top level.
    private func stoppedShort() async -> FilePickerPresenter {
        let presenter = FilePickerPresenter()
        presenter.rootProvider = { [dir] in dir }
        presenter.makeListing = { root in
            let listing = FileListing(root: root, timeLimit: 0)
            self.latestListing = listing
            return listing
        }
        presenter.present()
        await waitForReading(presenter)
        return presenter
    }

    /// Two files at the top that answer "note" poorly, and one below that
    /// answers it well, so it ranks above them when it arrives.
    private func writeNotes() throws {
        try write("nxxoxxtxxe.md")
        try write("nyyoyytyye.md")
        try write("sub/note.md")
    }

    private func searchingNotes() async -> FilePickerPresenter {
        let presenter = await stoppedShort()
        presenter.query = "note"
        await settleAsync("the top files to match", on: presenter) {
            presenter.rows.count == 2 && !presenter.isReading
                && presenter.filterTask == nil
        }
        return presenter
    }

    private func finishSearchingDeeper(
        _ presenter: FilePickerPresenter, expecting count: Int
    ) async {
        await settleAsync("the deeper search to finish", on: presenter) {
            presenter.deeper == .none && presenter.rows.count == count
        }
    }

    func testSearchDeeperIsOfferedOnlyWithAQuery() async throws {
        try write("alpha/one.swift")
        let presenter = await stoppedShort()

        XCTAssertEqual(presenter.deeper, .none)
        XCTAssertEqual(presenter.levelsRead, 1)

        presenter.query = "zzz"
        XCTAssertEqual(presenter.deeper, .offered)

        presenter.query = ""
        XCTAssertEqual(presenter.deeper, .none)
    }

    func testTypingAFoldersNameFindsAFileInsideIt() async throws {
        try write("alpha/one.swift")
        try write("beta/three.swift")
        let presenter = await stoppedShort()

        presenter.query = "alpha one"

        await settleAsync("the named folder to be read", on: presenter) {
            presenter.rows.map(\.relativePath) == ["alpha/one.swift"]
        }
    }

    func testAReopenedPickerReadsTheNamedFolderAgain() async throws {
        try write("alpha/one.swift")
        let presenter = await stoppedShort()
        presenter.query = "alpha one"
        await settleAsync("the named folder to be read", on: presenter) {
            !presenter.rows.isEmpty
        }
        presenter.dismiss()

        presenter.present()

        XCTAssertEqual(presenter.query, "alpha one")
        await settleAsync("the named folder to be read again", on: presenter) {
            presenter.rows.map(\.relativePath) == ["alpha/one.swift"]
        }
    }

    func testSearchingDeeperFindsTheRestAndTheRowGoes() async throws {
        try write("top.swift")
        try write("alpha/one.swift")
        try write("alpha/deep/two.swift")
        let presenter = await stoppedShort()
        presenter.query = "swift"
        await settleAsync("the top file to match", on: presenter) {
            presenter.rows.map(\.relativePath) == ["top.swift"]
        }

        presenter.searchDeeper()
        XCTAssertEqual(presenter.deeper, .running)
        await finishSearchingDeeper(presenter, expecting: 3)

        XCTAssertEqual(
            presenter.rows.map(\.relativePath).sorted(),
            ["alpha/deep/two.swift", "alpha/one.swift", "top.swift"]
        )
        XCTAssertNil(presenter.levelsRead)
    }

    func testWithNoMatchReturnGoesDeeper() async throws {
        try write("alpha/one.swift")
        let presenter = await stoppedShort()
        var opened = 0
        presenter.onOpen = { _ in opened += 1 }
        presenter.query = "one"
        await settleAsync("the last row to be highlighted", on: presenter) {
            presenter.isDeeperSelected
        }
        XCTAssertTrue(presenter.rows.isEmpty)

        presenter.commit()
        await finishSearchingDeeper(presenter, expecting: 1)

        XCTAssertFalse(presenter.isDeeperSelected)
        XCTAssertEqual(presenter.selectedIndex, 0)
        XCTAssertTrue(presenter.isPresented)
        XCTAssertEqual(opened, 0)
    }

    func testARowTheReaderMovedToKeepsTheHighlight() async throws {
        try writeNotes()
        let presenter = await searchingNotes()
        presenter.moveSelection(by: 1)
        let held = presenter.rows[1].id

        presenter.searchDeeper()
        await finishSearchingDeeper(presenter, expecting: 3)

        XCTAssertEqual(
            presenter.rows.first?.relativePath, "sub/note.md",
            "precondition: the file that arrived ranks above"
        )
        XCTAssertEqual(presenter.rows[presenter.selectedIndex].id, held)
    }

    func testUntilTheReaderMovesTheFirstRowHasTheHighlight() async throws {
        try writeNotes()
        let presenter = await searchingNotes()

        presenter.searchDeeper()
        await finishSearchingDeeper(presenter, expecting: 3)

        XCTAssertEqual(presenter.selectedIndex, 0)
        XCTAssertEqual(presenter.rows.first?.relativePath, "sub/note.md")
    }

    func testDownFromTheLastRowReachesSearchDeeperAndUpComesBack()
        async throws
    {
        try writeNotes()
        let presenter = await searchingNotes()

        presenter.moveSelection(by: 1)
        XCTAssertFalse(presenter.isDeeperSelected)
        presenter.moveSelection(by: 1)
        XCTAssertTrue(presenter.isDeeperSelected)
        presenter.moveSelection(by: 1)
        XCTAssertTrue(presenter.isDeeperSelected, "and no further")

        presenter.moveSelection(by: -1)
        XCTAssertFalse(presenter.isDeeperSelected)
        XCTAssertEqual(presenter.selectedIndex, 1)
    }

    func testCommandReturnOnTheLastRowOpensNothing() async throws {
        try writeNotes()
        let presenter = await searchingNotes()
        var opened = 0
        presenter.onOpen = { _ in opened += 1 }
        presenter.moveSelection(by: 2)
        presenter.moveSelection(by: 1)
        XCTAssertTrue(presenter.isDeeperSelected)

        presenter.commit(keepingOpen: true)

        XCTAssertEqual(presenter.deeper, .running)
        XCTAssertEqual(opened, 0)
    }

    // MARK: - Searching deeper from Browse

    private func browsingNotes() async -> FilePickerPresenter {
        let presenter = await searchingNotes()
        // With the query already typed, Browse reads nothing from disk that
        // could land later and start a match of its own.
        presenter.selectMode(.browse)
        await settleAsync("the tree to match", on: presenter) {
            presenter.filterTask == nil && presenter.treeRows.count == 3
        }
        return presenter
    }

    func testBrowsesFilterFindsAFileAfterSearchingDeeper() async throws {
        try writeNotes()
        let presenter = await browsingNotes()
        let deep = FilePaths.canonical(dir) + "/sub/note.md"

        presenter.searchDeeper()

        await settleAsync("the deeper file to show", on: presenter) {
            presenter.treeRows.contains { $0.path == deep }
        }
    }

    func testATreeRowTheReaderMovedToKeepsTheHighlight() async throws {
        try writeNotes()
        let presenter = await browsingNotes()
        presenter.moveTreeSelection(by: 2)
        let held = presenter.treeRows[presenter.treeSelectedIndex].path

        presenter.searchDeeper()
        await settleAsync("the deeper search to finish", on: presenter) {
            presenter.deeper == .none && presenter.treeRows.count == 5
        }

        XCTAssertEqual(
            presenter.treeRows[presenter.treeSelectedIndex].path, held
        )
    }

    /// A click selects a row and then acts on the selection.
    func testClickingATreeRowTakesTheHighlightOffTheLastRow() async throws {
        try writeNotes()
        let presenter = await browsingNotes()
        for _ in presenter.treeRows { presenter.moveTreeSelection(by: 1) }
        XCTAssertTrue(presenter.isDeeperSelected)

        presenter.selectTreeRow(presenter.treeRows[1])

        XCTAssertFalse(presenter.isDeeperSelected)
        XCTAssertEqual(presenter.treeSelectedIndex, 1)
    }

    // MARK: - Files arriving during a match

    /// Holds the first match it sees until released, and counts them all.
    @MainActor
    private final class HeldMatch {
        private(set) var starts = 0
        let isHeld = XCTestExpectation(description: "a match is held")
        private var continuation: CheckedContinuation<Void, Never>?

        func pass() async {
            starts += 1
            guard starts == 1 else { return }
            await withCheckedContinuation {
                continuation = $0
                isHeld.fulfill()
            }
        }

        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    /// Hold the next match, then let the rest of the folder arrive behind it
    /// in several batches.
    private func holdAMatchWhileTheRestArrives(
        _ presenter: FilePickerPresenter
    ) async throws -> HeldMatch {
        let held = HeldMatch()
        presenter.willMatch = { await held.pass() }
        let listing = try XCTUnwrap(latestListing)

        listing.onChange()
        await fulfillment(of: [held.isHeld], timeout: Self.presenterHangGuard)
        presenter.searchDeeper()
        await settleAsync("the rest to be read", on: presenter) {
            presenter.deeper == .none
        }
        for _ in 0..<3 { listing.onChange() }

        XCTAssertEqual(held.starts, 1, "the running match was left to finish")
        return held
    }

    func testArrivalsDuringAMatchStartOneMoreForTheRankedList() async throws {
        try writeNotes()
        let presenter = await searchingNotes()
        let held = try await holdAMatchWhileTheRestArrives(presenter)

        held.release()
        await settleAsync("the matches to end", on: presenter) {
            presenter.filterTask == nil && presenter.rows.count == 3
        }

        XCTAssertEqual(held.starts, 2)
        XCTAssertEqual(presenter.rows.first?.relativePath, "sub/note.md")
    }

    func testArrivalsDuringAMatchStartOneMoreForTheTree() async throws {
        try writeNotes()
        let presenter = await browsingNotes()
        let held = try await holdAMatchWhileTheRestArrives(presenter)

        held.release()
        await settleAsync("the matches to end", on: presenter) {
            presenter.filterTask == nil && presenter.treeRows.count == 5
        }

        XCTAssertEqual(held.starts, 2)
    }

    func testAMatchCancelledByEmptyingTheQueryOwesNoOther() async throws {
        try writeNotes()
        let presenter = await searchingNotes()
        let held = try await holdAMatchWhileTheRestArrives(presenter)
        let cancelled = try XCTUnwrap(presenter.filterTask)

        presenter.query = ""
        held.release()
        await cancelled.value

        XCTAssertEqual(held.starts, 1)
        XCTAssertNil(presenter.filterTask)
        XCTAssertTrue(presenter.rows.isEmpty, "the history, which is empty")
    }

    // MARK: - Dropping the list

    private struct Weakly { weak var listing: FileListing? }

    func testChangingTheFolderAndClosingDropTheOldList() async throws {
        try write("a.swift")
        let other = try sibling("other")
        try Data("x".utf8).write(to: other.appendingPathComponent("inner.rb"))
        var made: [Weakly] = []
        let presenter = FilePickerPresenter()
        presenter.rootProvider = { self.dir }
        presenter.makeListing = { root in
            let listing = FileListing(root: root)
            made.append(Weakly(listing: listing))
            return listing
        }
        presenter.present()
        await waitForReading(presenter)

        // A folder row is how a new root is chosen from the list.
        presenter.open(
            FilePickerItem(url: other, relativePath: "other", source: .folder)
        )

        XCTAssertEqual(made.count, 2)
        XCTAssertNil(made.first?.listing, "the old folder's list is gone")
        await waitForReading(presenter)
        presenter.query = "r"
        await settleAsync("the new folder to answer", on: presenter) {
            presenter.rows.map(\.relativePath) == ["inner.rb"]
        }

        presenter.dismiss()

        XCTAssertNil(made.last?.listing, "and closing drops the new one")
        XCTAssertEqual(presenter.readCount, 0)
        XCTAssertEqual(presenter.deeper, .none)
    }

    // MARK: - Remembering where it was left

    private func opened(owner: String, root: URL) -> FilePickerPresenter {
        let p = FilePickerPresenter()
        p.rootProvider = { root }
        p.ownerProvider = { owner }
        p.present()
        return p
    }

    /// Reopening the picker is returning to a place, not starting over.
    func testReopeningRestoresTheModeAndTheQuery() {
        let p = opened(owner: "one", root: dir)
        p.selectMode(.browse)
        p.query = "create"
        p.dismiss()

        p.present()

        XCTAssertEqual(p.mode, .browse)
        XCTAssertEqual(p.query, "create")
    }

    /// **The whole point of the Browse tab.** The folders a reader opened are
    /// still open, and they are there on the pass that draws the panel rather
    /// than filling in afterwards — the directories that were read are restored
    /// with the expansion that needed them.
    func testReopeningRestoresTheExpandedFoldersAtOnce() throws {
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("app/models"),
            withIntermediateDirectories: true
        )
        let root = FilePaths.canonical(dir)
        let p = opened(owner: "one", root: dir)
        p.selectMode(.browse)

        settle("the root to be read", on: p) { p.treeRows.count > 1 }
        p.moveTreeSelection(by: 1)
        XCTAssertEqual(p.treeRows[p.treeSelectedIndex].path, root + "/app")
        p.expandSelectedTreeRow()
        settle("app to be read", on: p) { p.treeRows.count > 2 }

        p.dismiss()
        p.present()

        XCTAssertEqual(
            p.treeRows.map(\.path),
            [root, root + "/app", root + "/app/models"],
            "restored whole, without waiting to be read again"
        )
        XCTAssertEqual(
            p.treeRows[p.treeSelectedIndex].path, root + "/app",
            "and on the row it was left on"
        )
    }

    /// **The reported defect.** Opening restored the query and then ran the
    /// ranked-list refresh unconditionally — which begins by cancelling the
    /// running scan, so it killed the one the restored filter had just started.
    /// The field showed the query and the tree showed everything.
    func testReopeningReappliesARestoredFilter() throws {
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("app"),
            withIntermediateDirectories: true
        )
        _ = try write("app/userthing.rb")
        _ = try write("unrelated.md")

        let p = opened(owner: "one", root: dir)
        p.selectMode(.browse)
        // Typed while the folder is still being read, which is the ordinary
        // case: the read finishing has to refresh the tree, not the ranked
        // list.
        p.query = "userthing"
        settle("the filter to land", on: p) { p.treeRows.count > 1 }
        let filtered = p.treeRows.map(\.path)
        XCTAssertFalse(
            filtered.contains { $0.hasSuffix("unrelated.md") },
            "precondition: the filter is actually filtering"
        )

        p.dismiss()
        p.present()
        settle("the filter to be reapplied", on: p) { p.treeRows.count > 1 }

        XCTAssertEqual(p.treeRows.map(\.path), filtered)
        XCTAssertEqual(p.query, "userthing")
    }

    /// Run the loop for a fixed span, for the case where what is asserted is
    /// that nothing arrives.
    private func spin(for seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// **A filter is poisoned on the way out of one, not only on the way into
    /// another.** Cancelling only when a new query arrives left the scan for a
    /// query just deleted free to land afterwards and repaint the tree with its
    /// matches: rows highlighted under an empty field, and the expansion the
    /// reader is browsing replaced by whatever matched.
    func testClearingAQueryCancelsTheFilterItWasRunning() throws {
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("app"),
            withIntermediateDirectories: true
        )
        _ = try write("app/userthing.rb")
        _ = try write("unrelated.md")

        let p = opened(owner: "one", root: dir)
        p.selectMode(.browse)
        p.query = "userthing"
        settle("the filter to answer once", on: p) { p.treeRows.count > 1 }
        XCTAssertFalse(
            p.treeRows.contains { $0.path.hasSuffix("unrelated.md") },
            "precondition: the filter is actually filtering"
        )

        // Both in one turn, so the second scan is certainly still in flight —
        // its ranking runs on a detached task that cannot have finished yet.
        p.query = "userthin"
        p.query = ""
        spin(for: 0.3)

        XCTAssertTrue(
            p.treeRows.contains { $0.path.hasSuffix("unrelated.md") },
            "the cancelled scan must not have repainted the tree"
        )
        XCTAssertTrue(
            p.treeRows.allSatisfy { $0.matchedOffsets.isEmpty },
            "no row is highlighted under an empty field"
        )
    }

    /// Scrolling a long way is not the same act as selecting, and coming back
    /// to the selection would undo the scroll a reader is asking to keep.
    func testReopeningAsksToScrollBackToWhereItWas() throws {
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("app"),
            withIntermediateDirectories: true
        )
        _ = try write("app/one.rb")
        let root = FilePaths.canonical(dir)

        let p = opened(owner: "one", root: dir)
        p.selectMode(.browse)
        settle("the root to be read", on: p) { p.treeRows.count > 1 }
        p.noteScrollTop(root + "/app", in: .browse)
        p.dismiss()

        p.present()
        settle("the scroll target to be claimed", on: p) {
            p.scrollTarget != nil
        }

        XCTAssertEqual(
            p.scrollTarget,
            .init(mode: .browse, id: root + "/app")
        )
        p.clearScrollTarget()
        XCTAssertNil(p.scrollTarget, "taken once, by whoever scrolled")
    }

    /// With nothing scrolled, the selection is the honest fallback — it is
    /// where the reader last acted.
    func testAReaderWhoNeverScrolledComesBackToTheirSelection() throws {
        _ = try write("only.rb")
        let root = FilePaths.canonical(dir)

        let p = opened(owner: "one", root: dir)
        p.selectMode(.browse)
        settle("the root to be read", on: p) { p.treeRows.count > 1 }
        p.moveTreeSelection(by: 1)
        let selected = p.treeRows[p.treeSelectedIndex].path
        p.dismiss()

        p.present()
        settle("the scroll target to be claimed", on: p) {
            p.scrollTarget != nil
        }

        XCTAssertEqual(p.scrollTarget, .init(mode: .browse, id: selected))
        XCTAssertNotEqual(selected, root)
    }

    /// Both tabs remember their own place, and the target says which list it is
    /// for — only one of them is on screen to act on it.
    func testTheRankedListRemembersItsOwnScrollPosition() throws {
        _ = try write("userthing.rb")
        // The canonical spelling, which is what a corpus row carries.
        let wanted = FilePaths.canonical(dir) + "/userthing.rb"

        let p = opened(owner: "one", root: dir)
        p.query = "userthing"
        settle("the scan to land", on: p) { !p.rows.isEmpty }
        p.noteScrollTop(wanted, in: .search)
        p.dismiss()

        p.present()
        settle("the scroll target to be claimed", on: p) {
            p.scrollTarget != nil
        }

        XCTAssertEqual(p.scrollTarget, .init(mode: .search, id: wanted))
    }

    /// One picker, one state per set — a session's tree is not another's.
    func testEachOwnerKeepsItsOwnState() {
        let p = FilePickerPresenter()
        var owner = "one"
        p.rootProvider = { self.dir }
        p.ownerProvider = { owner }

        p.present()
        p.selectMode(.browse)
        p.query = "first"
        p.dismiss()

        owner = "two"
        p.present()

        XCTAssertEqual(p.mode, .search, "a set nobody has opened starts fresh")
        XCTAssertEqual(p.query, "")

        p.dismiss()
        owner = "one"
        p.present()

        XCTAssertEqual(p.mode, .browse, "and the first set is still where it was")
        XCTAssertEqual(p.query, "first")
    }

    /// **State belongs to the set the panel was opened for**, not to whichever
    /// one is current when it closes.
    ///
    /// A host with one owner cannot tell the difference. A host with several can
    /// switch the active set while the panel is up, and asking a second time at
    /// dismiss files this set's tree under the next one's key — so the query
    /// comes back somewhere it was never typed.
    func testStateIsFiledUnderTheOwnerThePanelWasOpenedFor() {
        let p = FilePickerPresenter()
        var owner = "one"
        p.rootProvider = { self.dir }
        p.ownerProvider = { owner }

        p.present()
        p.query = "create"
        owner = "two"  // the host switches sets while the panel is up
        p.dismiss()

        owner = "one"
        p.present()
        XCTAssertEqual(p.query, "create", "filed under the set it was typed in")
        p.dismiss()

        owner = "two"
        p.present()
        XCTAssertEqual(
            p.query, "", "and the set that was never typed in stays empty"
        )
    }

    /// **The root decides whether there is anything to restore.** Every saved
    /// path is under the root it was saved against, so a host that has re-rooted
    /// since is being offered a tree of somewhere else.
    func testAChangedRootDiscardsTheSavedState() throws {
        let elsewhere = try sibling("rerooted")
        let p = FilePickerPresenter()
        var root = dir!
        p.rootProvider = { root }
        p.ownerProvider = { "one" }

        p.present()
        p.selectMode(.browse)
        p.query = "create"
        p.dismiss()

        root = elsewhere
        p.present()

        XCTAssertEqual(p.mode, .search)
        XCTAssertEqual(p.query, "", "nothing carried over to a different tree")
    }
}
