import XCTest

/// What the package promises about `GalacticChrome` that no compile shows, read
/// from its files.
final class GalacticChromePackageTests: XCTestCase {

    private static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// An app that uses a card imports `GalacticChrome` itself.
    func testTheLibraryImportsNoTerminalOrMarkdownModuleAndGalacticDoesNotReExportIt() throws {
        let imported = #"\bimport\s+((struct|class|enum|protocol|func|var|let|typealias)\s+)?(SwiftTerm|Galactic|Markdown)\b"#
        for (name, source) in try swiftSources(in: "Sources/GalacticChrome") {
            XCTAssertNil(source.range(of: imported, options: .regularExpression), name)
        }
        let reExported = #"@_exported\s+import\s+GalacticChrome"#
        for (name, source) in try swiftSources(in: "Sources/Galactic") {
            XCTAssertNil(source.range(of: reExported, options: .regularExpression), name)
        }
    }

    // MARK: - Helpers

    private func swiftSources(in folder: String) throws -> [(name: String, source: String)] {
        let root = Self.packageRoot.appendingPathComponent(folder)
        let sources = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
            .map { (name: $0.lastPathComponent, source: try String(contentsOf: $0, encoding: .utf8)) }
        XCTAssertFalse(sources.isEmpty, "no Swift read in \(folder)")
        return sources
    }
}
