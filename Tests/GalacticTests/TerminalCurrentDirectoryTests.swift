import AppKit
import XCTest

@testable import Galactic

/// The folder a terminal's child is in, asked of a real process.
@MainActor
final class TerminalCurrentDirectoryTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-cwd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeBackend() -> SwiftTermBackend {
        SwiftTermBackend(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    }

    /// Starts in `/`, so arriving at `folder` is the child's own `cd`.
    private func start(_ backend: SwiftTermBackend) {
        backend.startProcess(
            executable: "/bin/dash",
            args: ["-c", "cd \"$1\" && exec sleep \(ChildWait.childLife)", "dash", folder.path],
            environment: [],
            execName: "dash",
            currentDirectory: "/"
        )
    }

    /// Waits for the child's own `cd`: a busy Mac was measured taking 13 s to
    /// let the shell run at all. A failure names the folder last answered.
    private func assertArrives(
        in expected: URL, _ backend: SwiftTermBackend, _ message: String,
        line: UInt = #line
    ) {
        let wanted = FilePaths.canonical(expected)
        var last: String?
        _ = ChildWait.until {
            last = backend.currentDirectory.map(FilePaths.canonical)
            return last == wanted
        }
        XCTAssertEqual(last, wanted, message, line: line)
    }

    func testFollowsTheChildIntoAFolder() {
        let backend = makeBackend()
        start(backend)
        defer { backend.terminateProcess(signal: SIGKILL) }

        assertArrives(in: folder, backend, "the child's new folder was never answered")
    }

    func testADeletedFolderAnswersNil() throws {
        let backend = makeBackend()
        start(backend)
        defer { backend.terminateProcess(signal: SIGKILL) }
        assertArrives(in: folder, backend, "precondition: the child is there")

        try FileManager.default.removeItem(at: folder)

        XCTAssertNil(backend.currentDirectory)
    }

    func testABackendThatStartedNothingAnswersNil() {
        XCTAssertNil(makeBackend().currentDirectory)
    }
}
