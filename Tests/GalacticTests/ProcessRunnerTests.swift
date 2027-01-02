import XCTest
@testable import Galactic

/// A run lets go of its process once it has resolved.
///
/// The timeout timer's handler reaches back to the timer and holds the process
/// and both pipes, so a timer that never releases its handler keeps all of
/// them alive for the life of the host app.
final class ProcessRunnerTests: XCTestCase {

    func testAFailedLaunchReleasesItsProcess() {
        weak var weakProcess: Process?
        let resolved = expectation(description: "resolved")

        drive(
            executableURL: URL(fileURLWithPath: "/nonexistent/galactic-test"),
            track: { weakProcess = $0 }
        ) { result in
            if case .failure(ProcessRunError.launchFailed) = result {
                resolved.fulfill()
            }
        }

        wait(for: [resolved], timeout: ChildWait.limit)
        XCTAssertTrue(released { weakProcess }, "the failed run kept its process")
    }

    func testAFastFailingRunReleasesItsProcess() {
        weak var weakProcess: Process?
        let resolved = expectation(description: "resolved")

        drive(
            executableURL: URL(fileURLWithPath: "/usr/bin/false"),
            track: { weakProcess = $0 }
        ) { result in
            if case .failure(ProcessRunError.cliError) = result {
                resolved.fulfill()
            }
        }

        wait(for: [resolved], timeout: ChildWait.limit)
        // The EOF grace holds the run for two seconds after its pipes close.
        XCTAssertTrue(
            released { weakProcess },
            "the finished run kept its process"
        )
    }

    func testASynchronousRunThatCannotLaunchThrows() {
        XCTAssertThrowsError(try ProcessRunner.runSync(
            executableURL: URL(fileURLWithPath: "/nonexistent/galactic-test"),
            arguments: [],
            timeout: ChildWait.limit
        )) { error in
            guard case ProcessRunError.launchFailed = error else {
                return XCTFail("threw \(error)")
            }
        }
    }

    // MARK: - Time limit

    /// Until `run()` returns, a process's identifier reads 0, and `kill(0, …)`
    /// signals the caller's whole process group.
    func testALimitThatRunsOutDuringTheLaunchSignalsOnlyTheChild() {
        // Above the highest pid macOS gives out, and only noted, never signalled.
        let pid: pid_t = 99_999_999
        let process = StandInProcess()
        let resolved = DispatchSemaphore(value: 0)
        let recorder = SignalRecorder()

        drive(
            standIn: process,
            timeout: 0,
            launch: { _ in
                XCTAssertEqual(
                    resolved.wait(timeout: .now() + ChildWait.limit), .success
                )
                // What `run()` returning changes.
                process.identifier = pid
                process.started = true
            },
            send: recorder.record
        ) { _ in resolved.signal() }

        let waited = XCTWaiter.wait(
            for: [recorder.signalled], timeout: ChildWait.limit
        )
        guard waited == .completed else { return XCTFail("nothing signalled") }
        guard recorder.sent.allSatisfy({ $0.pid == pid }) else {
            return XCTFail("signalled \(recorder.sent.map(\.pid)), not \(pid)")
        }
        XCTAssertEqual(recorder.sent.first?.signal, SIGKILL)
    }

    func testAProcessThatStartsAfterItsLimitRanOutIsTerminated() {
        let resolved = DispatchSemaphore(value: 0)
        let exited = expectation(description: "exited")
        var child: Process?

        drive(
            executableURL: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["\(ChildWait.childLife)"],
            timeout: 0,
            launch: { process in
                XCTAssertEqual(
                    resolved.wait(timeout: .now() + ChildWait.limit), .success
                )
                process.terminationHandler = { _ in exited.fulfill() }
                try process.run()
            },
            // No SIGKILL, so that only `terminate()` can have ended it.
            send: { _, _ in 0 },
            track: { child = $0 }
        ) { _ in resolved.signal() }

        guard let child else { return XCTFail("no process") }
        defer { end(child) }
        let waited = XCTWaiter.wait(for: [exited], timeout: ChildWait.limit)
        guard waited == .completed else {
            return XCTFail("the late process was left running")
        }
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.terminationStatus, SIGTERM)
    }

    func testALaunchThatThrowsAfterItsLimitRanOutIsAnsweredOnce() {
        let resolved = DispatchSemaphore(value: 0)
        weak var weakProcess: Process?
        var answers: [String] = []

        drive(
            executableURL: URL(fileURLWithPath: "/nonexistent/galactic-test"),
            timeout: 0,
            launch: { _ in
                XCTAssertEqual(
                    resolved.wait(timeout: .now() + ChildWait.limit), .success
                )
                throw CocoaError(.fileNoSuchFile)
            },
            send: { _, _ in 0 },
            track: { weakProcess = $0 }
        ) { result in
            if case .failure(let error) = result {
                answers.append(error.localizedDescription)
            }
            resolved.signal()
        }

        // Released once nothing is left that could answer again.
        XCTAssertTrue(released { weakProcess })
        XCTAssertEqual(answers, ["galactic-test timed out after 0s"])
    }

    func testAProcessWithNoIdentifierIsNeverSignalled() {
        let recorder = SignalRecorder()
        weak var weakProcess: Process?
        var asked = false

        autoreleasepool {
            let process = StandInProcess()
            process.started = true
            process.onIdentifierRead = { asked = true }
            weakProcess = process
            drive(standIn: process, timeout: 0, send: recorder.send)
        }

        // Released once the SIGKILL step, the last to hold it, has run.
        XCTAssertTrue(released { weakProcess })
        XCTAssertTrue(asked, "the SIGKILL step never read the identifier")
        XCTAssertEqual(recorder.sent.map(\.pid), [])
    }

    func testACommandThatIgnoresSIGTERMIsKilledWhenItsLimitRunsOut() throws {
        let child = try startSleeping()
        defer { end(child) }
        let pid = child.processIdentifier
        let resolved = expectation(description: "resolved")
        let recorder = SignalRecorder()
        let process = StandInProcess()
        process.identifier = pid
        process.started = true
        process.onTerminate = { recorder.note(pid, SIGTERM) }
        var message: String?

        drive(standIn: process, timeout: 0.1, send: recorder.send) { result in
            if case .failure(let error as ProcessRunError) = result,
                case .timedOut = error {
                message = error.errorDescription
            }
            resolved.fulfill()
        }

        let waited = XCTWaiter.wait(
            for: [resolved, recorder.signalled], timeout: ChildWait.limit
        )
        guard waited == .completed else {
            return XCTFail("no SIGKILL: \(recorder.sent.map(\.signal))")
        }
        XCTAssertEqual(message, "stand-in timed out after 0s")
        // A limit that beats the launch's return stops the child twice over,
        // so only the order is pinned.
        XCTAssertEqual(recorder.sent.first?.signal, SIGTERM)
        XCTAssertTrue(recorder.sent.allSatisfy { $0.pid == pid })
        child.waitUntilExit()
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.terminationStatus, SIGKILL)
    }

    // MARK: - Standard input

    func testAChildReadsAllOfItsStandardInput() throws {
        // More than a pipe holds.
        let input = Data((0..<1 << 20).map { UInt8(truncatingIfNeeded: $0) })

        let output = try ProcessRunner.runSync(
            executableURL: URL(fileURLWithPath: "/bin/cat"),
            arguments: [],
            stdin: input,
            timeout: ChildWait.limit
        )

        XCTAssertEqual(output, input)
    }

    /// A write to a child that has exited raises SIGPIPE, which would end the
    /// test process here.
    func testAChildThatExitsBeforeItsInputIsWrittenIsAnsweredOnce() {
        let resolved = DispatchSemaphore(value: 0)
        let exited = DispatchSemaphore(value: 0)
        weak var weakProcess: Process?
        var answers: [String] = []

        drive(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            // More than a pipe holds.
            stdin: Data(count: 1 << 20),
            timeout: 0,
            launch: { process in
                XCTAssertEqual(
                    resolved.wait(timeout: .now() + ChildWait.limit), .success
                )
                process.terminationHandler = { _ in exited.signal() }
                try process.run()
                XCTAssertEqual(
                    exited.wait(timeout: .now() + ChildWait.limit), .success
                )
            },
            send: { _, _ in 0 },
            track: { weakProcess = $0 }
        ) { result in
            if case .failure(let error) = result {
                answers.append(error.localizedDescription)
            } else {
                answers.append("success")
            }
            resolved.signal()
        }

        // Released once nothing is left that could answer again.
        XCTAssertTrue(released { weakProcess })
        XCTAssertEqual(answers, ["true timed out after 0s"])
    }

    // MARK: - Helpers

    private func drive(
        executableURL: URL,
        arguments: [String] = [],
        stdin: Data? = nil,
        timeout: TimeInterval = ChildWait.limit,
        launch: (Process) throws -> Void = { try $0.run() },
        send: @escaping (pid_t, Int32) -> Int32 = kill,
        track: (Process) -> Void,
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        autoreleasepool {
            let (process, out, err, inPipe) = ProcessRunner.makeProcess(
                executableURL: executableURL,
                arguments: arguments,
                stdin: stdin,
                currentDirectory: nil
            )
            track(process)
            ProcessRunner.drive(
                process: process,
                stdout: out,
                stderr: err,
                stdin: stdin,
                stdinPipe: inPipe,
                binary: executableURL.lastPathComponent,
                timeout: timeout,
                onLaunch: nil,
                launch: launch,
                send: send,
                completion: completion
            )
        }
    }

    private func drive(
        standIn process: StandInProcess,
        timeout: TimeInterval,
        launch: (Process) throws -> Void = { _ in },
        send: @escaping (pid_t, Int32) -> Int32,
        completion: @escaping (Result<Data, Error>) -> Void = { _ in }
    ) {
        ProcessRunner.drive(
            process: process,
            stdout: Pipe(),
            stderr: Pipe(),
            stdin: nil,
            stdinPipe: nil,
            binary: "stand-in",
            timeout: timeout,
            onLaunch: nil,
            launch: launch,
            send: send,
            completion: completion
        )
    }

    /// A real child for a stand-in to name.
    private func startSleeping() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["\(ChildWait.childLife)"]
        try process.run()
        return process
    }

    private func end(_ process: Process) {
        let pid = process.processIdentifier
        if process.isRunning, pid > 0 { kill(pid, SIGKILL) }
    }

    private func released(_ object: () -> AnyObject?) -> Bool {
        ChildWait.until {
            RunLoop.current.run(until: Date())
            return autoreleasepool { object() == nil }
        }
    }
}

/// Stands in for `kill`: notes what it was asked to signal. `send` also passes
/// on a real process id, so a test never signals a process group.
private final class SignalRecorder: @unchecked Sendable {
    let signalled = XCTestExpectation(description: "signalled")
    private let lock = NSLock()
    private var noted: [(pid: pid_t, signal: Int32)] = []

    var sent: [(pid: pid_t, signal: Int32)] { lock.withLock { noted } }

    func note(_ pid: pid_t, _ signal: Int32) {
        lock.withLock { noted.append((pid, signal)) }
    }

    func record(_ pid: pid_t, _ signal: Int32) -> Int32 {
        note(pid, signal)
        signalled.fulfill()
        return 0
    }

    func send(_ pid: pid_t, _ signal: Int32) -> Int32 {
        note(pid, signal)
        defer { signalled.fulfill() }
        return pid > 0 ? kill(pid, signal) : -1
    }
}

/// A `Process` that starts nothing: it answers as it is told to, and its
/// `terminate()` only notes that it was asked.
private final class StandInProcess: Process, @unchecked Sendable {
    var started = false
    var identifier: Int32 = 0
    var onIdentifierRead: () -> Void = {}
    var onTerminate: () -> Void = {}
    override var isRunning: Bool { started }
    override var processIdentifier: Int32 {
        onIdentifierRead()
        return identifier
    }
    override var terminationHandler: (@Sendable (Process) -> Void)? {
        get { nil }
        set {}
    }
    override func terminate() { onTerminate() }
}
