import XCTest
@testable import Galactic

final class ClaudeSessionGuardTests: XCTestCase {

    private var spawned: [pid_t] = []

    override func tearDown() {
        for pid in spawned {
            killpg(pid, SIGKILL)
            kill(pid, SIGKILL)
            var status: Int32 = 0
            waitpid(pid, &status, WNOHANG)
        }
        spawned = []
        super.tearDown()
    }

    // MARK: - Listing

    // The shape `claude agents --json` prints: background workers carry a
    // short id and no pid while they are not running.
    private let listing = Data(#"""
    [
      {"pid":null,"sessionId":"87c2a138-d72f-4892-a0fc-8989d8c0398d","kind":"background","status":null,"id":"87c2a138"},
      {"pid":4242,"sessionId":"aaaa0000-0000-0000-0000-000000000001","kind":"background","status":"busy","id":"aaaa0000","startedAt":1795192800000},
      {"pid":28774,"cwd":"/Users/x/.assist-ant/workspace","kind":"interactive","startedAt":1795192834331,"sessionId":"1bf7ef4e-2059-4ea9-affa-eae1fee320e2","status":"idle"},
      {"pid":29017,"cwd":"/Users/x/projects","kind":"interactive","startedAt":1795192848743,"sessionId":"c601b842-f194-46fc-9cd7-23a79702285c","status":"busy"}
    ]
    """#.utf8)

    func testOnlyLiveHoldersOfTheWantedIdsAreReturned() throws {
        let holders = try ClaudeSessionGuard.holders(
            in: listing,
            of: ["1BF7EF4E-2059-4EA9-AFFA-EAE1FEE320E2", "87c2a138-d72f-4892-a0fc-8989d8c0398d"]
        )
        XCTAssertEqual(holders, [
            ClaudeSessionHolder(
                pid: 28774,
                sessionId: "1bf7ef4e-2059-4ea9-affa-eae1fee320e2",
                kind: "interactive",
                status: "idle",
                startedAt: Date(timeIntervalSince1970: 1_795_192_834.331)
            ),
        ])
    }

    func testABackgroundHolderKeepsItsShortId() throws {
        let holders = try ClaudeSessionGuard.holders(
            in: listing, of: ["aaaa0000-0000-0000-0000-000000000001"]
        )
        XCTAssertEqual(holders.count, 1)
        XCTAssertTrue(holders[0].isBackground)
        XCTAssertTrue(holders[0].isBusy)
        XCTAssertEqual(holders[0].id, "aaaa0000")
    }

    func testNoMatchIsAnEmptyList() throws {
        XCTAssertTrue(try ClaudeSessionGuard.holders(in: listing, of: ["nope"]).isEmpty)
    }

    func testAnUnreadableListingThrows() {
        XCTAssertThrowsError(try ClaudeSessionGuard.holders(in: Data("nope".utf8), of: ["a"]))
    }

    func testAListingThatCannotRunIsUnknownNotNone() async {
        let guardian = ClaudeSessionGuard(claudePath: "/nonexistent/claude")
        let lookup = await guardian.holders(of: ["a"])
        guard case .unknown = lookup else {
            return XCTFail("expected .unknown, got \(lookup)")
        }
    }

    // MARK: - Identity

    func testAProcessThatBeganBeforeTheRecordedStartIsTheHolder() throws {
        let pid = try spawn("sleep 30")
        let holder = holder(pid, startedAt: Date())
        XCTAssertEqual(ClaudeSessionGuard.identity(of: holder), .same)
    }

    // What a recycled pid looks like: the process there began after the
    // holder recorded its start.
    func testAProcessThatBeganAfterTheRecordedStartIsNotTheHolder() throws {
        let pid = try spawn("sleep 30")
        let holder = holder(pid, startedAt: Date().addingTimeInterval(-60))
        XCTAssertEqual(ClaudeSessionGuard.identity(of: holder), .other)
    }

    func testAHolderWithoutAStartCannotBeVerified() throws {
        let pid = try spawn("sleep 30")
        XCTAssertEqual(ClaudeSessionGuard.identity(of: holder(pid, startedAt: nil)), .unverifiable)
    }

    // MARK: - Stopping

    func testStoppingAnInteractiveHolderReturnsOnceItHasExited() async throws {
        let pid = try spawn("sleep 30")
        try await ClaudeSessionGuard.stop(interactive: holder(pid, startedAt: Date()))
        XCTAssertTrue(reaped(pid))
    }

    func testAHolderIgnoringTheHangupIsStoppedByTheEscalation() async throws {
        let pid = try spawnIgnoringHangup()
        try await ClaudeSessionGuard.stop(
            interactive: holder(pid, startedAt: Date()),
            steps: [(0.05, SIGTERM), (0.1, SIGKILL)]
        )
        // Its `sleep` running out would end the stop too.
        XCTAssertEqual(signalThatEnded(pid), SIGKILL, "the escalation didn't end the holder")
    }

    // Positive control: the polite signals alone leave it running, so the case
    // above is the escalation's doing.
    func testAHolderIgnoringTheHangupSurvivesThePoliteSignals() throws {
        let answers = childFile()
        let pid = try spawnIgnoringHangup(answeringIn: answers)
        XCTAssertEqual(killpg(pid, SIGHUP), 0)
        XCTAssertEqual(killpg(pid, SIGTERM), 0)
        XCTAssertEqual(ChildWait.fate(of: pid, answeringIn: answers), .answered)
    }

    // Positive control for the two cases above: a recycled pid is refused and
    // left running.
    func testAProcessThatIsNotTheHolderIsLeftRunning() async throws {
        let pid = try spawn("sleep 30")
        do {
            try await ClaudeSessionGuard.stop(
                interactive: holder(pid, startedAt: Date().addingTimeInterval(-60))
            )
            XCTFail("a process that began after the holder was signalled")
        } catch let error as ClaudeSessionGuardError {
            XCTAssertEqual(error, .notTheHolder(pid))
        }
        XCTAssertEqual(kill(pid, 0), 0, "the refused process was signalled")
    }

    // The holder exits between being verified and being sent the hangup: the
    // send fails with ESRCH, and the exit it already watches ends the stop.
    func testAHolderThatExitsBeforeTheHangupIsStopped() async throws {
        let pid = try spawn("sleep 30")
        try await ClaudeSessionGuard.stop(
            interactive: holder(pid, startedAt: Date()),
            steps: [],
            send: { _, target, _ in
                kill(target, SIGKILL)
                errno = ESRCH
                return false
            }
        )
        XCTAssertTrue(reaped(pid))
    }

    // pid 1 is one we may not signal. The stand-in `send` means only signal 0
    // ever reaches it.
    func testAFailedHangupForAnotherReasonIsReported() async throws {
        do {
            try await ClaudeSessionGuard.stop(
                interactive: holder(1, startedAt: Date()),
                steps: [],
                send: { _, _, _ in
                    errno = EPERM
                    return false
                }
            )
            XCTFail("a hangup refused with EPERM was taken as a stop")
        } catch let error as ClaudeSessionGuardError {
            XCTAssertEqual(error, .signalFailed(1, EPERM))
        }
    }

    // A worker `claude stop` leaves running is ended by the escalation that
    // follows it. The stop command is a stand-in that does nothing.
    func testAWorkerTheStopCommandLeavesRunningIsEndedByTheEscalation() async throws {
        let pid = try spawnIgnoringHangup()
        let worker = ClaudeSessionHolder(
            pid: pid, sessionId: "s", kind: "background", status: "busy",
            startedAt: Date(), id: "w"
        )
        try await ClaudeSessionGuard.stop(
            worker, steps: [(0.05, SIGTERM), (0.1, SIGKILL)], politely: { _ in }
        )
        XCTAssertTrue(reaped(pid))
    }

    // MARK: - The `claude stop` command

    func testAStopCommandThatRunsOutOfTimeIsFollowedByTheForcedStop() async throws {
        let pid = try spawnIgnoringHangup()
        let guardian = ClaudeSessionGuard(claudePath: try standInThatNeverStops(), timeout: 1)
        try await guardian.stop(worker(pid, startedAt: Date()))
        XCTAssertEqual(signalThatEnded(pid), SIGKILL, "the forced stop didn't end the holder")
    }

    func testAStopCommandThatRunsOutOfTimeHangsUpTheHolderFirst() async throws {
        let guardian = ClaudeSessionGuard(claudePath: try standInThatNeverStops(), timeout: 1)
        let deadline = Date().addingTimeInterval(ChildWait.limit)
        var written = ""
        // The forced stop can kill a slow shell before it writes anything, which
        // says nothing about order, so another holder is asked.
        repeat {
            let signals = childFile()
            let pid = try spawnWritingDownItsSignal(to: signals)
            try await guardian.stop(worker(pid, startedAt: Date()))
            XCTAssertTrue(reaped(pid))
            written = (try? String(contentsOf: signals, encoding: .utf8)) ?? ""
        } while written.isEmpty && Date() < deadline
        XCTAssertEqual(written, "HUP\n", "the first signal wasn't the hangup")
    }

    func testAStopCommandThatFailsIsReportedAndTheHolderLeftRunning() async throws {
        let pid = try spawn("sleep \(ChildWait.childLife)")
        let guardian = ClaudeSessionGuard(claudePath: try standIn("exit 1"))
        do {
            try await guardian.stop(worker(pid, startedAt: Date()))
            XCTFail("a failed `claude stop` was taken as a stop")
        } catch ProcessRunError.cliError(_, let status, _) {
            XCTAssertEqual(status, 1)
        }
        XCTAssertNotNil(ClaudeSessionGuard.processStart(pid), "the holder was stopped")
    }

    func testWithoutAStartAStopCommandThatRunsOutOfTimeIsReported() async throws {
        let pid = try spawn("sleep \(ChildWait.childLife)")
        let guardian = ClaudeSessionGuard(claudePath: try standInThatNeverStops(), timeout: 1)
        do {
            try await guardian.stop(worker(pid, startedAt: nil))
            XCTFail("a `claude stop` that ran out of time was taken as a stop")
        } catch ProcessRunError.timedOut {}
        XCTAssertNotNil(ClaudeSessionGuard.processStart(pid), "the holder was stopped")
    }

    // A listing that fails, one that isn't JSON and one that prints nothing.
    private let unreadableListings = ["exit 1", "echo nope", ":"]

    func testWithoutAStartAStopIsUnconfirmedWhenTheListingCannotBeRead() async throws {
        let pid = try spawn("sleep \(ChildWait.childLife)")
        for later in unreadableListings {
            let guardian = ClaudeSessionGuard(
                claudePath: try standInListingOnce(pid, then: later)
            )
            guard case .found(let holders) = await guardian.holders(of: ["s"]) else {
                return XCTFail("precondition: the worker was not listed")
            }
            do {
                try await guardian.stop(holders[0])
                XCTFail("`\(later)` was taken as a stop")
            } catch let error as ClaudeSessionGuardError {
                XCTAssertEqual(error, .unconfirmed("s"), later)
            }
        }
    }

    func testWithoutAStartAGoneProcessHasStoppedThoughTheListingCannotBeRead() async throws {
        for later in unreadableListings {
            let pid = try spawn("sleep \(ChildWait.childLife)")
            let guardian = ClaudeSessionGuard(
                claudePath: try standInListingOnce(pid, then: later)
            )
            guard case .found(let holders) = await guardian.holders(of: ["s"]) else {
                return XCTFail("precondition: the worker was not listed")
            }
            kill(pid, SIGKILL)
            XCTAssertTrue(reaped(pid), "precondition: the holder never exited")
            do {
                try await guardian.stop(holders[0])
            } catch {
                XCTFail("`\(later)`: \(error.localizedDescription)")
            }
        }
    }

    func testAnUnconfirmedStopSaysToTryAgain() {
        XCTAssertEqual(
            ClaudeSessionGuardError.unconfirmed("s").errorDescription,
            "Claude Code couldn't say whether the session holding s has stopped. "
                + "Try again in a moment."
        )
    }

    func testWithoutAStartAStopIsDoneOnceTheListingNoLongerNamesIt() async throws {
        let pid = try spawn("sleep \(ChildWait.childLife)")
        let guardian = ClaudeSessionGuard(claudePath: try standIn(#"""
        [ "$1" = stop ] && exit 0
        echo '[]'
        """#))
        try await guardian.stop(worker(pid, startedAt: nil))
    }

    func testWithoutAStartAWorkerStillListedIsReportedRunning() async throws {
        let pid = try spawn("sleep \(ChildWait.childLife)")
        let guardian = ClaudeSessionGuard(claudePath: try standIn(#"""
        [ "$1" = stop ] && exit 0
        echo '[{"pid":\#(pid),"sessionId":"s","kind":"background","id":"w"}]'
        """#))
        do {
            try await guardian.stop(worker(pid, startedAt: nil))
            XCTFail("a worker still listed was taken as stopped")
        } catch let error as ClaudeSessionGuardError {
            XCTAssertEqual(error, .stillRunning("s"))
        }
    }

    func testAListingSlowerThanFiveSecondsIsHeard() async throws {
        let guardian = ClaudeSessionGuard(claudePath: try standIn(#"""
        sleep 6
        echo '[{"pid":4242,"sessionId":"s","kind":"background","id":"w"}]'
        """#))
        let lookup = await guardian.holders(of: ["s"])
        XCTAssertEqual(
            lookup,
            .found([ClaudeSessionHolder(pid: 4242, sessionId: "s", kind: "background", id: "w")])
        )
    }

    // A holder that has exited but isn't reaped: the real send to its group is
    // refused with EPERM, not ESRCH.
    func testAHolderThatExitsUnreapedBeforeTheHangupIsStopped() async throws {
        let pid = try spawn("sleep \(ChildWait.childLife)")
        try await ClaudeSessionGuard.stop(
            interactive: holder(pid, startedAt: Date()),
            steps: [],
            send: { signal, target, group in
                kill(target, SIGKILL)
                XCTAssertTrue(ChildWait.until { ClaudeSessionGuard.processStart(target) == nil })
                let sent = ProcessTreeSignal.send(signal, to: target, group: group)
                let code = errno
                XCTAssertFalse(sent)
                XCTAssertEqual(code, EPERM)
                errno = code
                return sent
            }
        )
        XCTAssertTrue(reaped(pid))
    }

    // Stands in for a holder that has begun to exit: refused while still there.
    // The step that ends it is scheduled only once the refusal is taken as going.
    func testAHolderStillThereWhenItsGroupRefusesTheHangupIsStopped() async throws {
        let pid = try spawn("sleep \(ChildWait.childLife)")
        try await ClaudeSessionGuard.stop(
            interactive: holder(pid, startedAt: Date()),
            steps: [(0.05, SIGKILL)],
            send: { _, _, _ in
                errno = EPERM
                return false
            }
        )
        XCTAssertEqual(signalThatEnded(pid), SIGKILL)
    }

    func testAHolderReapedBeforeTheRefusedHangupIsJudgedIsStopped() async throws {
        let pid = try spawn("sleep \(ChildWait.childLife)")
        try await ClaudeSessionGuard.stop(
            interactive: holder(pid, startedAt: Date()),
            steps: [],
            send: { _, target, _ in
                kill(target, SIGKILL)
                XCTAssertTrue(self.reaped(target))
                errno = EPERM
                return false
            }
        )
    }

    func testAHolderAlreadyGoneReturnsAtOnce() async throws {
        let pid = try spawn("exit 0")
        XCTAssertTrue(reaped(pid), "precondition: the holder never exited")
        try await ClaudeSessionGuard.stop(interactive: holder(pid, startedAt: Date()))
    }

    // MARK: - Helpers

    private func holder(_ pid: pid_t, startedAt: Date?) -> ClaudeSessionHolder {
        ClaudeSessionHolder(
            pid: pid, sessionId: "s", kind: "interactive", status: "idle", startedAt: startedAt
        )
    }

    private func worker(_ pid: pid_t, startedAt: Date?) -> ClaudeSessionHolder {
        ClaudeSessionHolder(
            pid: pid, sessionId: "s", kind: "background", status: "busy",
            startedAt: startedAt, id: "w"
        )
    }

    /// A script standing in for `claude`, run with the guard's arguments.
    private func standIn(_ script: String) throws -> String {
        let file = childFile()
        try "#!/bin/sh\n\(script)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    /// A `claude` that lists the worker the first time it is asked, and runs
    /// `later` after that.
    private func standInListingOnce(_ pid: pid_t, then later: String) throws -> String {
        let listed = childFile()
        return try standIn(#"""
        [ "$1" = stop ] && exit 0
        if [ -e '\#(listed.path)' ]; then \#(later); exit; fi
        : > '\#(listed.path)'
        echo '[{"pid":\#(pid),"sessionId":"s","kind":"background","id":"w"}]'
        """#)
    }

    /// `exec`, so that ending the command at its time limit leaves no `sleep`
    /// behind.
    private func standInThatNeverStops() throws -> String {
        try standIn("exec sleep \(ChildWait.childLife)")
    }

    /// A shell leading a group of its own, as a terminal's child does. The
    /// test runner passes on an ignored SIGHUP, which a terminal's child would
    /// not have, so dispositions are reset to the defaults.
    private func spawn(_ script: String) throws -> pid_t {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var defaults = sigset_t()
        sigfillset(&defaults)
        posix_spawnattr_setsigdefault(&attr, &defaults)
        var unblocked = sigset_t()
        sigemptyset(&unblocked)
        posix_spawnattr_setsigmask(&attr, &unblocked)
        posix_spawnattr_setflags(
            &attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
        )
        posix_spawnattr_setpgroup(&attr, 0)

        let args = ["/bin/sh", "-c", script]
        var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, "/bin/sh", nil, &attr, &argv, environ)
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(result)) }
        spawned.append(pid)
        return pid
    }

    /// Returns once the shell has installed its trap, so no signal arrives
    /// before it is in place. Given `answers`, it writes there when sent SIGINFO.
    private func spawnIgnoringHangup(answeringIn answers: URL? = nil) throws -> pid_t {
        let ready = childFile()
        let answer = answers.map { "trap 'echo > \"\($0.path)\"' INFO; " } ?? ""
        let pid = try spawn(
            "trap '' HUP TERM; \(answer): > '\(ready.path)'; sleep \(ChildWait.childLife) & "
                + "while kill -0 $! 2>/dev/null; do wait; done"
        )
        guard ChildWait.until({ FileManager.default.fileExists(atPath: ready.path) }) else {
            throw NSError(
                domain: "ClaudeSessionGuardTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "the shell never installed its trap"]
            )
        }
        return pid
    }

    /// A shell that writes to `file` which of SIGHUP and SIGTERM it was first to
    /// handle, and exits.
    private func spawnWritingDownItsSignal(to file: URL) throws -> pid_t {
        let ready = childFile()
        let pid = try spawn(
            "trap 'echo HUP > \"\(file.path)\"; exit' HUP; "
                + "trap 'echo TERM > \"\(file.path)\"; exit' TERM; "
                + "sleep \(ChildWait.childLife) & : > '\(ready.path)'; wait"
        )
        XCTAssertTrue(
            ChildWait.until { FileManager.default.fileExists(atPath: ready.path) },
            "the shell never installed its traps"
        )
        return pid
    }

    /// The test process is the parent, so it reaps; polled so a stop that
    /// failed fails the case instead of hanging the suite.
    private func reaped(_ pid: pid_t) -> Bool {
        var status: Int32 = 0
        return ChildWait.until { waitpid(pid, &status, WNOHANG) == pid }
    }

    /// Nil when it ended by itself, or never did. Reaps it.
    private func signalThatEnded(_ pid: pid_t) -> Int32? {
        var status: Int32 = 0
        guard ChildWait.until({ waitpid(pid, &status, WNOHANG) == pid }) else { return nil }
        let signal = status & 0x7f
        return signal == 0 ? nil : signal
    }
}
