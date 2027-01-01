import AppKit
import Combine
import XCTest

@testable import Galactic

/// The search panel's lifecycle, its seams, and its per-owner memory.
///
/// The engine has its own suite against real files; what only this file can
/// assert is the modal behaviour and the state that survives a close — plus the
/// mutual exclusion with the picker, which is the one piece of cross-presenter
/// coupling in the package and therefore the one nothing else would catch.
@MainActor
final class FileSearchPresenterTests: XCTestCase {

    private var root: URL!
    private var home: URL!

    override func setUpWithError() throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-presenter-\(UUID().uuidString)")
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-home-\(UUID().uuidString)")
        setenv("GALACTIC_HOME", home.path, 1)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        unsetenv("GALACTIC_HOME")
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: home)
    }

    private func presenter(owner: @escaping () -> String = { "default" })
        -> FileSearchPresenter
    {
        let p = FileSearchPresenter()
        p.rootProvider = { [weak self] in self?.root }
        p.ownerProvider = owner
        return p
    }

    // MARK: - Opening and closing

    func testToggleOpensThenCloses() {
        let p = presenter()

        p.toggle()
        XCTAssertTrue(p.isPresented)

        p.toggle()
        XCTAssertFalse(p.isPresented)
    }

    func testTheRootIsAskedForEveryTimeItOpens() {
        var asked = 0
        let p = presenter()
        p.rootProvider = { [weak self] in
            asked += 1
            return self?.root
        }

        p.present()
        p.dismiss()
        p.present()

        XCTAssertEqual(asked, 2, "never cached — a host is free to re-root")
    }

    func testASecondPresentIsIgnored() {
        let p = presenter()
        p.present()
        p.query = "typed"

        p.present()

        XCTAssertEqual(
            p.query, "typed", "the guard is against itself, not a reset"
        )
    }

    func testDismissingAClosedPanelIsHarmless() {
        let p = presenter()
        p.dismiss()
        XCTAssertFalse(p.isPresented)
    }

    func testTheEscapeMonitorLivesExactlyAsLongAsThePanel() {
        let p = presenter()
        XCTAssertNil(p.focus.escapeMonitor)

        p.present()
        XCTAssertNotNil(p.focus.escapeMonitor)

        p.dismiss()
        XCTAssertNil(p.focus.escapeMonitor)
    }

    func testASecondPresentDoesNotStackASecondMonitor() {
        let p = presenter()
        p.present()
        let first = p.focus.escapeMonitor
        defer { p.dismiss() }

        p.present()

        XCTAssertTrue(
            (first as AnyObject) === (p.focus.escapeMonitor as AnyObject)
        )
    }

    // MARK: - Per-owner memory

    func testAQueryComesBackForTheSameOwner() {
        let p = presenter()
        p.present()
        p.query = "needle"
        p.dismiss()

        p.present()

        XCTAssertEqual(p.query, "needle")
    }

    func testTheCaseSettingComesBackToo() {
        let p = presenter()
        p.present()
        p.toggleCaseSensitivity()
        XCTAssertTrue(p.isCaseSensitive)
        p.dismiss()

        p.present()

        XCTAssertTrue(p.isCaseSensitive)
    }

    func testTwoOwnersKeepSeparateQueries() {
        var owner = "a"
        let p = presenter(owner: { owner })

        p.present()
        p.query = "alpha"
        p.dismiss()

        owner = "b"
        p.present()
        XCTAssertEqual(p.query, "", "a set that has never searched starts empty")
        p.query = "beta"
        p.dismiss()

        owner = "a"
        p.present()
        XCTAssertEqual(p.query, "alpha")

        p.dismiss()
        owner = "b"
        p.present()
        XCTAssertEqual(p.query, "beta")
    }

    /// A host may switch file sets while the panel is open. The owner is
    /// captured when it opens, so what it remembers goes back to the set it was
    /// opened for — asking again on the way out filed one set's query under
    /// another set's key, and both then read back the wrong one.
    func testSwitchingSetsWhileOpenDoesNotMisfileTheQuery() {
        var owner = "a"
        let p = presenter(owner: { owner })
        p.present()
        p.query = "alpha"

        owner = "b"
        p.dismiss()

        p.present()
        XCTAssertEqual(
            p.query, "",
            "set b has never been searched and must not inherit a's query"
        )

        p.dismiss()
        owner = "a"
        p.present()
        XCTAssertEqual(p.query, "alpha", "and a's own query is intact")
    }

    /// A query is about a root. Answering a remembered one against a different
    /// root would be a different question.
    func testAChangedRootDiscardsTheSavedQuery() throws {
        let p = presenter()
        p.present()
        p.query = "needle"
        p.dismiss()

        let other = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-other-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: other, withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: other) }
        p.rootProvider = { other }

        p.present()

        XCTAssertEqual(p.query, "")
        XCTAssertFalse(p.isCaseSensitive)
    }

    // MARK: - Searching

    func testCommittingAnEmptyQueryDoesNothing() {
        let p = presenter()
        var runs = 0
        p.onRun = { _ in runs += 1 }
        p.present()
        p.query = "   "

        p.commit()

        XCTAssertEqual(runs, 0)
        XCTAssertTrue(p.isPresented, "and the panel stays up to be corrected")
    }

    func testTheContextSettingIsAskedOfTheHost() async throws {
        let p = presenter()
        var asked = 0
        p.contextLinesProvider = {
            asked += 1
            return 4
        }
        p.present()
        p.query = "needle"

        let run = await committedRun(p)

        XCTAssertGreaterThan(asked, 0)
        XCTAssertEqual(run.query.contextLines, 4)
    }

    func testTheCaseSettingReachesTheRun() async throws {
        let p = presenter()
        p.present()
        p.query = "needle"
        p.toggleCaseSensitivity()

        let run = await committedRun(p)

        XCTAssertEqual(run.query.isCaseSensitive, true)
    }

    func testTheQueryIsTrimmedBeforeItIsRun() async throws {
        let p = presenter()
        p.present()
        p.query = "  needle  "

        let run = await committedRun(p)

        XCTAssertEqual(run.query.text, "needle")
    }

    /// Dismissed before handing over, like the picker's open, so a host acting
    /// synchronously need not think about ordering.
    func testTheRunIsDeliveredAfterThePanelHasClosed() async throws {
        let p = presenter()
        p.present()
        p.query = "needle"

        var presentedWhenDelivered: Bool?
        _ = await committedRun(p) { _ in
            presentedWhenDelivered = p.isPresented
        }

        XCTAssertEqual(presentedWhenDelivered, false)
    }

    func testTheLastRunIsRememberedForTheOwner() async throws {
        let p = presenter()
        p.present()
        p.query = "needle"

        _ = await committedRun(p)

        p.present()
        XCTAssertNotNil(
            p.lastRun, "so the panel can summarise what it last found"
        )
    }

    func testProgressIsPublishedAndThenCleared() async throws {
        try writeNestedMatch()
        let p = presenter()
        p.present()
        p.query = "needle"
        var published: [FileSearchEngine.Progress] = []
        let watching = p.$progress.sink { progress in
            if let progress { published.append(progress) }
        }
        defer { watching.cancel() }

        _ = await committedRun(p)

        XCTAssertEqual(published.last, .reading(2, of: 2))
        XCTAssertNil(p.progress)
    }

    func testClosingWhileSearchingLeavesNothingSearching() async throws {
        try writeNestedMatch()
        let p = presenter()
        var made: FileListing?
        p.makeListing = {
            let listing = FileListing(root: $0)
            made = listing
            return listing
        }
        var runs = 0
        p.onRun = { _ in runs += 1 }
        p.present()
        p.query = "needle"
        p.commit()
        XCTAssertTrue(p.isSearching)

        // The engine's own handler still runs, ahead of the wait's.
        let listing = try XCTUnwrap(made)
        let rested = expectation(description: "the listing rests")
        let engineChange = listing.onChange
        listing.onChange = { [weak listing] in
            engineChange()
            if listing?.reading == FileListing.Reading.none { rested.fulfill() }
        }
        p.dismiss()
        await fulfillment(of: [rested], timeout: ChildWait.limit)
        // A read of files started by the listing resting would be here.
        await p.engine.task?.value

        XCTAssertFalse(p.isSearching)
        XCTAssertNil(p.progress)
        XCTAssertEqual(runs, 0)
    }

    // MARK: - Search deeper

    func testARunCutShortCanSearchDeeper() async throws {
        try writeNestedMatch()
        let p = presenter()
        cutShort(p)
        p.present()
        p.query = "needle"

        let run = await committedRun(p)
        p.present()

        XCTAssertFalse(run.coversWholeFolder)
        XCTAssertTrue(p.canSearchDeeper)
    }

    func testAWholeRunCannotSearchDeeper() async throws {
        try writeNestedMatch()
        let p = presenter()
        p.present()
        p.query = "needle"

        let run = await committedRun(p)
        p.present()

        XCTAssertTrue(run.coversWholeFolder)
        XCTAssertFalse(p.canSearchDeeper)
    }

    func testAChangedQuestionCannotSearchDeeper() async throws {
        try writeNestedMatch()
        let p = presenter()
        cutShort(p)
        p.present()
        p.query = "needle"
        _ = await committedRun(p)
        p.present()

        p.query = "needles"
        XCTAssertFalse(p.canSearchDeeper)

        p.query = "needle "
        XCTAssertTrue(p.canSearchDeeper, "it is trimmed before it is asked")

        p.toggleCaseSensitivity()
        XCTAssertFalse(p.canSearchDeeper)
    }

    func testSearchingDeeperDeliversAWholeRun() async throws {
        try writeNestedMatch()
        let p = presenter()
        cutShort(p)
        p.present()
        p.query = "needle"
        _ = await committedRun(p)
        p.present()

        let run = await deliveredRun(p, after: { p.searchDeeper() })
        p.present()

        XCTAssertTrue(run.coversWholeFolder)
        XCTAssertEqual(
            run.files.map(\.relativePath), ["inner/deep.txt", "top.txt"]
        )
        XCTAssertFalse(p.canSearchDeeper)
    }

    func testARunThatLandsAfterTheFolderChangedCannotSearchDeeper() async throws {
        try writeNestedMatch()
        let inner = root.appendingPathComponent("inner")
        var folder: URL = root
        let p = presenter()
        p.rootProvider = { folder }
        p.onChangeRoot = { folder = $0 }
        cutShort(p)
        p.present()
        p.query = "needle"

        _ = await deliveredRun(p, after: {
            p.commit()
            p.rootFieldModel.beginEditing()
            p.rootFieldModel.edit(inner.path)
            p.rootFieldModel.commit()
        })
        p.present()

        XCTAssertNotNil(p.lastRun)
        XCTAssertFalse(p.canSearchDeeper)
    }

    // MARK: - Standing down

    func testTheKeyboardClaimFollowsPresentation() {
        let p = FileSearchPresenter.shared
        defer {
            p.dismiss()
            p.rootProvider = { nil }
        }
        p.rootProvider = { nil }
        XCTAssertFalse(FileSearchPresenter.isClaimingKeyboard)

        p.present()

        XCTAssertTrue(FileSearchPresenter.isClaimingKeyboard)
    }

    func testTheModalRegisterSeesAnOpenPanel() {
        let p = FileSearchPresenter.shared
        defer {
            p.dismiss()
            p.rootProvider = { nil }
        }
        p.rootProvider = { nil }

        p.present()

        XCTAssertTrue(GalacticModals.isClaimingKeyboard)
        XCTAssertTrue(ModalState.isPresenting(over: nil))
    }

    // MARK: - One card at a time

    func testOpeningTheSearcherClosesThePicker() {
        let picker = FilePickerPresenter.shared
        let searcher = FileSearchPresenter.shared
        defer {
            picker.dismiss()
            searcher.dismiss()
            picker.rootProvider = { nil }
            searcher.rootProvider = { nil }
        }
        picker.rootProvider = { nil }
        searcher.rootProvider = { nil }
        picker.present()
        XCTAssertTrue(picker.isPresented)

        searcher.present()

        XCTAssertFalse(
            picker.isPresented,
            "two cards at the same anchor would overlap"
        )
        XCTAssertTrue(searcher.isPresented)
    }

    func testOpeningThePickerClosesTheSearcher() {
        let picker = FilePickerPresenter.shared
        let searcher = FileSearchPresenter.shared
        defer {
            picker.dismiss()
            searcher.dismiss()
            picker.rootProvider = { nil }
            searcher.rootProvider = { nil }
        }
        picker.rootProvider = { nil }
        searcher.rootProvider = { nil }
        searcher.present()
        XCTAssertTrue(searcher.isPresented)

        picker.present()

        XCTAssertFalse(searcher.isPresented)
        XCTAssertTrue(picker.isPresented)
    }

    // MARK: - Re-rooting

    private func makeDir(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true
        )
        return url
    }

    func testTheRootFieldOpensHoldingTheCurrentRoot() {
        let p = presenter()

        p.present()

        XCTAssertEqual(p.rootFieldModel.field.text, root.path)
    }

    /// Filled every time rather than kept, so the field always says where you
    /// actually are — a path abandoned last time is not an answer to that.
    func testBeginningToEditRefillsFromTheRoot() {
        let p = presenter()
        p.present()
        p.rootFieldModel.edit("/somewhere/else")

        p.rootFieldModel.beginEditing()

        XCTAssertEqual(p.rootFieldModel.field.text, root.path)
        XCTAssertTrue(p.rootFieldModel.isEditing)
    }

    func testCommittingAValidPathReportsTheChange() throws {
        let inner = try makeDir("inner")
        let p = presenter()
        var reported: [URL] = []
        p.onChangeRoot = { reported.append($0) }
        p.present()
        p.rootFieldModel.beginEditing()
        p.rootFieldModel.edit(inner.path)

        p.rootFieldModel.commit()

        XCTAssertEqual(reported.map(\.path), [inner.path])
        XCTAssertFalse(p.rootFieldModel.isEditing, "and the caret goes back to the query")
    }

    /// A typo has to stay on screen to be corrected. Closing the field would
    /// hide it and leave the reader wondering what happened.
    func testCommittingAPathThatDoesNotExistRefusesAndStays() {
        let p = presenter()
        var reported = 0
        p.onChangeRoot = { _ in reported += 1 }
        p.present()
        p.rootFieldModel.beginEditing()
        p.rootFieldModel.edit(root.path + "/nope")

        p.rootFieldModel.commit()

        XCTAssertEqual(reported, 0)
        XCTAssertTrue(p.rootFieldModel.isEditing)
    }

    func testCommittingAFileRefuses() throws {
        let file = root.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        let p = presenter()
        var reported = 0
        p.onChangeRoot = { _ in reported += 1 }
        p.present()
        p.rootFieldModel.beginEditing()
        p.rootFieldModel.edit(file.path)

        p.rootFieldModel.commit()

        XCTAssertEqual(reported, 0)
    }

    /// The divergence from the picker, asserted because it is the opposite of
    /// what the neighbouring panel does: you re-root from here in order to run
    /// the same query somewhere else.
    func testTheQuerySurvivesAReRoot() throws {
        let inner = try makeDir("inner")
        let p = presenter()
        p.present()
        p.query = "needle"
        p.rootFieldModel.beginEditing()
        p.rootFieldModel.edit(inner.path)

        p.rootFieldModel.commit()

        XCTAssertEqual(p.query, "needle")
    }

    func testTheLastRunDoesNotSurviveAReRoot() async throws {
        let inner = try makeDir("inner")
        let p = presenter()
        p.present()
        p.query = "needle"
        _ = await committedRun(p)
        p.present()
        XCTAssertNotNil(p.lastRun)

        p.rootFieldModel.beginEditing()
        p.rootFieldModel.edit(inner.path)
        p.rootFieldModel.commit()

        XCTAssertNil(
            p.lastRun, "it described a root that is no longer being asked about"
        )
    }

    func testRevertingPutsTheRootBackAndLeaves() {
        let p = presenter()
        p.present()
        p.rootFieldModel.beginEditing()
        p.rootFieldModel.edit("/somewhere/else")

        p.rootFieldModel.revert()

        XCTAssertEqual(p.rootFieldModel.field.text, root.path)
        XCTAssertFalse(p.rootFieldModel.isEditing)
    }

    func testEditingOffersTheFoldersInside() async throws {
        try makeDir("alpha")
        try makeDir("beta")
        let p = presenter()
        p.present()
        p.rootFieldModel.beginEditing()

        p.rootFieldModel.edit(root.path + "/")
        try await settleRootRows(p)

        XCTAssertEqual(
            p.rootFieldModel.rows.map(\.relativePath), ["alpha", "beta"]
        )
    }

    func testTypingNarrowsTheOfferedFolders() async throws {
        try makeDir("alpha")
        try makeDir("beta")
        let p = presenter()
        p.present()
        p.rootFieldModel.beginEditing()

        p.rootFieldModel.edit(root.path + "/al")
        try await settleRootRows(p)

        XCTAssertEqual(p.rootFieldModel.rows.map(\.relativePath), ["alpha"])
    }

    func testTabCompletesAnUnambiguousFolder() throws {
        try makeDir("alpha")
        let p = presenter()
        p.present()
        p.rootFieldModel.beginEditing()
        p.rootFieldModel.edit(root.path + "/al")

        p.rootFieldModel.complete()

        XCTAssertEqual(p.rootFieldModel.field.text, root.path + "/alpha/")
    }

    /// Typing after picking must drop the pick: the row that was chosen may not
    /// even be offered now, and carrying the index would commit whatever
    /// landed at it.
    func testTypingClearsAPick() async throws {
        try makeDir("alpha")
        let p = presenter()
        p.present()
        p.rootFieldModel.beginEditing()
        p.rootFieldModel.edit(root.path + "/")
        try await settleRootRows(p)
        p.rootFieldModel.moveSelection(by: 1)
        XCTAssertNotNil(p.rootFieldModel.field.selection)

        p.rootFieldModel.edit(root.path + "/a")

        XCTAssertNil(p.rootFieldModel.field.selection)
    }

    func testAPickedFolderIsWhatCommits() async throws {
        let alpha = try makeDir("alpha")
        try makeDir("beta")
        let p = presenter()
        var reported: [URL] = []
        p.onChangeRoot = { reported.append($0) }
        p.present()
        p.rootFieldModel.beginEditing()
        p.rootFieldModel.edit(root.path + "/")
        try await settleRootRows(p)
        p.rootFieldModel.moveSelection(by: 1)

        p.rootFieldModel.commit()

        XCTAssertEqual(reported.map(\.path), [alpha.path])
    }

    func testLeavingTheFieldOffersNothing() async throws {
        try makeDir("alpha")
        let p = presenter()
        p.present()
        p.rootFieldModel.beginEditing()
        p.rootFieldModel.edit(root.path + "/")
        try await settleRootRows(p)
        XCTAssertFalse(p.rootFieldModel.rows.isEmpty)

        p.rootFieldModel.endEditing()

        XCTAssertTrue(
            p.rootFieldModel.rows.isEmpty,
            "a list left up would claim the panel is still asking"
        )
    }

    /// The panel opens on the query, not on the root: searching is what it is
    /// for and re-rooting is the rarer errand.
    func testThePanelDoesNotOpenEditingTheRoot() {
        let p = presenter()
        p.present()
        XCTAssertFalse(p.rootFieldModel.isEditing)
    }

    // MARK: - Helper

    private func writeNestedMatch() throws {
        try Data("needle\n".utf8).write(to: root.appendingPathComponent("top.txt"))
        let inner = try makeDir("inner")
        try Data("needle\n".utf8).write(to: inner.appendingPathComponent("deep.txt"))
    }

    /// A time limit of nothing lists the top level only.
    private func cutShort(_ p: FileSearchPresenter) {
        p.makeListing = { FileListing(root: $0, timeLimit: 0) }
    }

    /// Wait for the offered folders to land.
    ///
    /// The directory is read off the main actor, the same way the picker reads
    /// one — Tab answers synchronously because a keypress needs an answer now,
    /// but the list is incidental and is allowed to arrive. Awaited rather than
    /// spun: spinning would block the actor the rows need in order to land.
    private func settleRootRows(
        _ p: FileSearchPresenter, timeout: TimeInterval = ChildWait.limit
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while p.rootFieldModel.rows.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertFalse(p.rootFieldModel.rows.isEmpty, "no folders were ever offered")
    }

    /// Commit and await the run.
    ///
    /// Awaited rather than spun: this class is `@MainActor` and so is the
    /// presenter's completion, so pumping the run loop here would block the
    /// actor the result needs in order to arrive. The first version of this
    /// helper did exactly that and every search test timed out.
    private func committedRun(
        _ p: FileSearchPresenter,
        extra: @escaping (FileSearchRun) -> Void = { _ in }
    ) async -> FileSearchRun {
        await deliveredRun(p, extra: extra, after: { p.commit() })
    }

    /// The run that arrives once `start` has been called.
    private func deliveredRun(
        _ p: FileSearchPresenter,
        extra: @escaping (FileSearchRun) -> Void = { _ in },
        after start: () -> Void
    ) async -> FileSearchRun {
        await withCheckedContinuation { continuation in
            var resumed = false
            p.onRun = { run in
                extra(run)
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: run)
            }
            start()
        }
    }
}
