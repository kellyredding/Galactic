import XCTest

/// `bin/clean-env` runs from this package; ReleaseKit's own specs prove the rest.
final class CleanEnvTests: XCTestCase {

    func testItKeepsAListedVariableDropsAnotherAndPassesOnTheStatus() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("bin/clean-env")
        process.arguments = ["/bin/sh", "-c", "echo \"${LANG-unset} ${MADE_UP-unset}\"; exit 7"]
        process.environment = ["LANG": "kept", "MADE_UP": "leaked"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        XCTAssertEqual(String(decoding: data, as: UTF8.self), "kept unset\n")
        XCTAssertEqual(process.terminationStatus, 7)
    }
}
