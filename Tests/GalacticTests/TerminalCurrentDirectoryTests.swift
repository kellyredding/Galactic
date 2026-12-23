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
            executable: "/bin/sh",
            args: ["-c", "cd \"$1\" && exec sleep 30", "sh", folder.path],
            environment: [],
            execName: "sh",
            currentDirectory: "/"
        )
    }

    private func isIn(_ expected: URL, _ backend: SwiftTermBackend) -> Bool {
        let deadline = Date().addingTimeInterval(10)
        let wanted = FilePaths.canonical(expected)
        while Date() < deadline {
            if backend.currentDirectory.map(FilePaths.canonical) == wanted {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return false
    }

    func testFollowsTheChildIntoAFolder() {
        let backend = makeBackend()
        start(backend)
        defer { backend.terminateProcess(signal: SIGKILL) }

        XCTAssertTrue(isIn(folder, backend))
    }

    func testADeletedFolderAnswersNil() throws {
        let backend = makeBackend()
        start(backend)
        defer { backend.terminateProcess(signal: SIGKILL) }
        XCTAssertTrue(isIn(folder, backend), "precondition: the child is there")

        try FileManager.default.removeItem(at: folder)

        XCTAssertNil(backend.currentDirectory)
    }

    func testABackendThatStartedNothingAnswersNil() {
        XCTAssertNil(makeBackend().currentDirectory)
    }
}
