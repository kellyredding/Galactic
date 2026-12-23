import Foundation

/// The folder names a search never goes into: the built-in list for the folder
/// being searched, adjusted by what someone chose.
///
/// Only the changes are stored, in one file every host reads, so an improvement
/// to the built-in list still reaches someone who has changed theirs.
public enum SkippedFolders {

    struct Changes: Codable, Equatable {
        var added: Set<String> = []
        var removed: Set<String> = []
    }

    static var file: URL {
        GalacticPaths.root.appendingPathComponent("skipped-folders.json")
    }

    // MARK: - The built-in lists

    /// Directory names never gone into: the noise every project has, and no
    /// more. `lib`, `src`, `bin` and `vendor` are often real source.
    public static let defaultSkipList: Set<String> = [
        // Version control
        ".git", ".hg", ".svn",
        // Node
        "node_modules", "bower_components", ".next", ".nuxt", "dist",
        // Swift and Xcode
        ".build", "build", "DerivedData", ".swiftpm", "Pods",
        // Ruby
        ".bundle", "tmp", "log",
        // Python
        "__pycache__", ".venv", "venv", ".tox", ".mypy_cache",
        ".pytest_cache", ".ruff_cache",
        // Rust, and other build output
        "target", ".gradle", ".terraform", ".dart_tool",
        // Caches and tooling
        ".cache", ".parcel-cache", ".turbo", "coverage", ".idea",
        // Deleted files. macOS refuses to open `~/.Trash`, and nobody opens a
        // file from there.
        ".Trash", ".Trashes",
        // Galactic's own storage, so a search never finds its own results.
        ".galactic",
    ]

    /// Also skipped when the root takes in the home directory: large, and rarely
    /// opened from. `Documents`, `Desktop`, `Downloads` and `.rubies` (installed
    /// gems' source) stay in, because people do open those.
    public static let homeSkipList: Set<String> = defaultSkipList.union(
        homeOnlyNames
    )

    /// Skipped only under home: a checkout's `Library` or `go` is source.
    public static let homeOnlyNames: Set<String> = [
        // Hundreds of thousands of files no one browses.
        "Library",
        // A package, not a folder. `Pictures` stays in, since images render.
        "Photos Library.photoslibrary",
        // A container mount: somebody else's file system.
        "OrbStack",
        // A Go workspace, which is a module cache.
        "go",
    ]

    /// The built-in list for a root, decided by what the root is, so every host
    /// gets the same answer.
    public static func skipList(forRoot root: URL) -> Set<String> {
        coversHomeDirectory(FilePaths.canonical(root))
            ? homeSkipList : defaultSkipList
    }

    /// Whether a root is the home directory or something containing it.
    static func coversHomeDirectory(_ canonicalRoot: String) -> Bool {
        let home = FilePaths.canonical(
            URL(fileURLWithPath: NSHomeDirectory())
        )
        return canonicalRoot == home
            || FilePaths.relative(home, under: canonicalRoot) != nil
    }

    // MARK: - With someone's changes

    /// What a search of `root` skips. The built-in list alone when the changes
    /// can't be read.
    public static func list(forRoot root: URL) -> Set<String> {
        adjusted(skipList(forRoot: root))
    }

    /// Every name skipped anywhere, the home-only ones included.
    public static func all() -> Set<String> {
        adjusted(homeSkipList)
    }

    /// Throws, changing nothing, when the existing changes can't be read:
    /// saving over them would lose them.
    public static func skip(_ name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var next = try changes()
        next.removed.remove(name)
        next.added.insert(name)
        try save(next)
    }

    /// Throws on the same terms as `skip`.
    public static func unskip(_ name: String) throws {
        var next = try changes()
        next.added.remove(name)
        if homeSkipList.contains(name) {
            next.removed.insert(name)
        }
        try save(next)
    }

    static func changes() throws -> Changes {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return Changes()
        }
        return try JSONDecoder().decode(Changes.self, from: data)
    }

    private static func adjusted(_ builtIn: Set<String>) -> Set<String> {
        guard let changes = try? changes() else { return builtIn }
        return builtIn.union(changes.added).subtracting(changes.removed)
    }

    private static func save(_ changes: Changes) throws {
        GalacticPaths.prepare()
        try JSONEncoder().encode(changes).write(to: file, options: .atomic)
    }
}
