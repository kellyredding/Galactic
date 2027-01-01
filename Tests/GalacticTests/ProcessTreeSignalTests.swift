import XCTest
@testable import Galactic

/// What a terminal's child started dies with it.
///
/// Each case spawns `/bin/dash` leading a group of its own, as forkpty makes a
/// terminal's child, with a `sleep` under it standing in for a process the
/// child started in that group.
final class ProcessTreeSignalTests: XCTestCase {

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

    func testSignallingTheGroupStopsWhatTheLeaderStarted() throws {
        let (leader, child) = try spawnLeader()

        let group = ProcessTreeSignal.group(of: leader)
        XCTAssertEqual(group, leader)

        ProcessTreeSignal.send(SIGTERM, to: leader, group: group)
        reap(leader)

        XCTAssertTrue(gone(child), "the leader's child outlived the group signal")
        XCTAssertFalse(ProcessTreeSignal.isAlive(pid: leader, group: group))
    }

    // Positive control: without the group, the same child survives, which is
    // what lets the case above tell the two apart.
    func testSignallingOnlyTheLeaderLeavesItsChildRunning() throws {
        let answers = childFile()
        let (leader, child) = try spawnLeader(childAnswersIn: answers)

        XCTAssertTrue(ProcessTreeSignal.send(SIGTERM, to: leader, group: nil))
        XCTAssertTrue(exited(leader), "the leader outlived the signal it was sent")

        XCTAssertEqual(ChildWait.fate(of: child, answeringIn: answers), .answered)
        XCTAssertTrue(ProcessTreeSignal.isAlive(pid: leader, group: leader))
    }

    func testAChildInTheHostsGroupIsNotSignalledAsAGroup() throws {
        let pid = try spawn(script: "sleep 30", ownGroup: false)
        XCTAssertNil(ProcessTreeSignal.group(of: pid))
    }

    // The escalation is handed nothing but the group, which is what lets it
    // finish after the backend that began the stop has been released.
    func testEscalationStopsAGroupThatIgnoresThePoliteSignals() throws {
        let (leader, child) = try spawnLeader(ignoring: "HUP TERM")

        ProcessTreeSignal.send(SIGHUP, to: leader, group: leader)
        ProcessTreeSignal.escalate(
            group: leader, steps: [(0.05, SIGTERM), (0.1, SIGKILL)]
        )

        XCTAssertTrue(exited(leader), "the leader outlived the escalation")
        XCTAssertTrue(gone(child), "the leader's child outlived the escalation")
    }

    // Positive control: the same group survives the polite signals on their
    // own, so the case above is the escalation's doing.
    func testThePoliteSignalsAloneLeaveAnIgnoringGroupRunning() throws {
        let leaderAnswers = childFile()
        let childAnswers = childFile()
        let (leader, child) = try spawnLeader(
            ignoring: "HUP TERM", leaderAnswersIn: leaderAnswers, childAnswersIn: childAnswers
        )

        XCTAssertTrue(ProcessTreeSignal.send(SIGHUP, to: leader, group: leader))
        XCTAssertTrue(ProcessTreeSignal.send(SIGTERM, to: leader, group: leader))

        XCTAssertEqual(ChildWait.fate(of: leader, answeringIn: leaderAnswers), .answered)
        XCTAssertEqual(ChildWait.fate(of: child, answeringIn: childAnswers), .answered)
    }

    func testEachFirstSignalHasItsEscalation() {
        XCTAssertEqual(
            ProcessTreeSignal.escalation(after: SIGHUP).map(\.signal),
            [SIGTERM, SIGKILL]
        )
        XCTAssertEqual(
            ProcessTreeSignal.escalation(after: SIGTERM).map(\.signal),
            [SIGKILL]
        )
        XCTAssertTrue(ProcessTreeSignal.escalation(after: SIGKILL).isEmpty)
    }

    // MARK: - Helpers

    /// `ignoring` names signals the leader ignores, which its child inherits.
    /// Each writes to the file it is given when sent SIGINFO, as `sleep` does
    /// by itself.
    private func spawnLeader(
        ignoring signals: String? = nil,
        leaderAnswersIn leaderAnswers: URL? = nil,
        childAnswersIn childAnswers: URL? = nil
    ) throws -> (leader: pid_t, child: pid_t) {
        let pidFile = childFile()

        let trap = signals.map { "trap '' \($0); " } ?? ""
        let answer = leaderAnswers.map { "trap 'echo > \"\($0.path)\"' INFO; " } ?? ""
        let output = childAnswers.map { " > '\($0.path)' 2>&1" } ?? ""
        let leader = try spawn(
            script: "\(trap)\(answer)sleep \(ChildWait.childLife)\(output) & echo $! > '\(pidFile.path)'; "
                + "while kill -0 $! 2>/dev/null; do wait; done",
            ownGroup: true
        )

        var child: pid_t?
        _ = ChildWait.until {
            let text = try? String(contentsOf: pidFile, encoding: .utf8)
            child = text.flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return child != nil
        }
        guard let child else {
            throw NSError(
                domain: "ProcessTreeSignalTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "the leader never reported its child's pid"]
            )
        }
        return (leader, child)
    }

    private func spawn(script: String, ownGroup: Bool) throws -> pid_t {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        if ownGroup {
            posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
            posix_spawnattr_setpgroup(&attr, 0)
        }

        let args = ["/bin/dash", "-c", script]
        var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, "/bin/dash", nil, &attr, &argv, environ)
        guard result == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(result))
        }
        spawned.append(pid)
        return pid
    }

    private func reap(_ pid: pid_t) {
        var status: Int32 = 0
        waitpid(pid, &status, 0)
    }

    /// Polls rather than blocks, so a leader the escalation failed to stop
    /// fails the case instead of hanging the suite.
    private func exited(_ pid: pid_t) -> Bool {
        var status: Int32 = 0
        return ChildWait.until { waitpid(pid, &status, WNOHANG) == pid }
    }

    /// The child is reparented once its leader exits, so it can only be
    /// polled, not waited on.
    private func gone(_ pid: pid_t) -> Bool {
        ChildWait.until { kill(pid, 0) != 0 }
    }
}
