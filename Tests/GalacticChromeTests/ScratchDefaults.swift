import XCTest

/// A UserDefaults kept in a temporary folder of its own, gone when discarded.
struct ScratchDefaults {
    let defaults: UserDefaults
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-chrome-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A suite named by a path is kept at that path.
        defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("defaults").path))
    }

    func discard() {
        try? FileManager.default.removeItem(at: folder)
    }
}
