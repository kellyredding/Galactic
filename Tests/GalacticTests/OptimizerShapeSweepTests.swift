import XCTest

/// No Swift here is written in either shape Swift's optimizer miscompiles
/// (swiftlang/swift#92698), which only an optimized build of a host shows.
///
/// The rules are ast-grep's (Lint/rules, configured by sgconfig.yml), so the
/// same rules Galaxy and A Plus run guard this package too.
final class OptimizerShapeSweepTests: XCTestCase {

    func testTheRulesPassTheirOwnTests() throws {
        guard let run = try astGrep(["test", "--skip-snapshot-tests"]) else { return }
        XCTAssertEqual(run.status, 0, run.output)
    }

    func testNoSwiftIsWrittenInAShapeTheOptimizerMiscompiles() throws {
        guard let run = try astGrep(["scan"]) else { return }
        XCTAssertEqual(run.status, 0, run.output)
    }

    // MARK: - Helpers

    private static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Runs ast-grep from the package root; nil, with a failure saying how to
    /// install it, when it isn't installed.
    private func astGrep(_ arguments: [String]) throws -> (status: Int32, output: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["ast-grep"] + arguments
        process.currentDirectoryURL = Self.packageRoot
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // env exits 127 when it can't find the command.
        if process.terminationStatus == 127 {
            XCTFail("ast-grep is missing (the sweep's structural rules for Swift). Run: brew install ast-grep")
            return nil
        }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
