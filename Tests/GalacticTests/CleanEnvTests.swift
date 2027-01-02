import XCTest

/// `bin/clean-env` runs from this package; ReleaseKit's own specs prove the rest.
final class CleanEnvTests: XCTestCase {

    private let script = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("bin/clean-env")

    func testItKeepsAListedVariableDropsAnotherAndPassesOnTheStatus() throws {
        let process = Process()
        process.executableURL = script
        process.arguments = ["/bin/dash", "-c", "echo \"${LANG-unset} ${MADE_UP-unset}\"; exit 7"]
        process.environment = ["LANG": "kept", "MADE_UP": "leaked"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        XCTAssertEqual(String(decoding: data, as: UTF8.self), "kept unset\n")
        XCTAssertEqual(process.terminationStatus, 7)
    }

    func testAShellTraceNeverPrintsATokenFromAGitSetting() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-px", script.path, "/usr/bin/true"]
        process.environment = [
            "GIT_CONFIG_COUNT": "1",
            "GIT_CONFIG_KEY_0": "credential.https://github.com.helper",
            "GIT_CONFIG_VALUE_0": "!echo password=made-up-token",
        ]
        let pipe = Pipe()
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let trace = String(decoding: data, as: UTF8.self)

        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(trace.contains("+ set +x"), "the trace was on, and stopped here")
        XCTAssertFalse(trace.contains("made-up-token"))
    }

    func testTheCheckStartsEverySwiftThroughIt() throws {
        let code = try checkCode()
        let all = code.components(separatedBy: "swift ").count - 1
        let cleaned = code.ranges(of: #/bin/clean-env (\w+=\w+ )*swift /#).count

        XCTAssertGreaterThan(cleaned, 0)
        XCTAssertEqual(all, cleaned, "bin/check starts a swift without bin/clean-env")
    }

    func testTheCheckRunsTheTestsUnbuffered() throws {
        XCTAssertTrue(
            try checkCode().contains("NSUnbufferedIO=YES swift test"),
            "a run stopped at the limit would name no test"
        )
    }

    /// `bin/check` without its comments.
    private func checkCode() throws -> String {
        let check = script.deletingLastPathComponent().appendingPathComponent("check")
        return try String(contentsOf: check, encoding: .utf8)
            .split(separator: "\n")
            .filter { !$0.drop(while: \.isWhitespace).hasPrefix("#") }
            .joined(separator: "\n")
    }
}
