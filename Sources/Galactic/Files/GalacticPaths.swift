import Foundation

/// Where Galactic keeps what every host shares, and what keeps it private.
///
/// `~/.galactic/` is outside any application's own container, so every Galactic
/// application reads the same files.
public enum GalacticPaths {

    /// `GALACTIC_HOME` overrides it, so tests never touch the real one.
    public static var root: URL {
        if let override = ProcessInfo.processInfo.environment["GALACTIC_HOME"] {
            return URL(fileURLWithPath: override)
        }
        // A test that doesn't redirect it still must not write to the real one.
        if NSClassFromString("XCTestCase") != nil {
            return URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("galactic-tests-\(getpid())")
        }
        return URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".galactic")
    }

    // MARK: - Creation and hygiene

    /// Create the directory, then assert the privacy properties, each time: a
    /// restore or a copy made by hand can undo any of them.
    @discardableResult
    public static func prepare() -> Bool {
        let manager = FileManager.default
        do {
            try manager.createDirectory(
                at: root,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try manager.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: root.path
            )

            // Time Machine. The sanctioned API, and it needs no privileges.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var marked = root
            try marked.setResourceValues(values)

            // Spotlight, which would otherwise index what is kept here.
            let neverIndex = root.appendingPathComponent(".metadata_never_index")
            if !manager.fileExists(atPath: neverIndex.path) {
                manager.createFile(atPath: neverIndex.path, contents: Data())
            }
            return true
        } catch {
            return false
        }
    }

    /// Whether the privacy properties currently hold. For the smoke check, and
    /// for anyone debugging a directory that has been moved around by hand.
    public static func privacyHolds() -> (
        excludedFromBackup: Bool, spotlightMarker: Bool, permissions: Bool
    ) {
        let manager = FileManager.default
        let excluded =
            (try? root.resourceValues(forKeys: [.isExcludedFromBackupKey]))?
            .isExcludedFromBackup ?? false
        let marker = manager.fileExists(
            atPath: root.appendingPathComponent(".metadata_never_index").path
        )
        let mode =
            (try? manager.attributesOfItem(atPath: root.path))?[
                .posixPermissions
            ] as? NSNumber
        return (excluded, marker, mode?.int16Value == 0o700)
    }
}
