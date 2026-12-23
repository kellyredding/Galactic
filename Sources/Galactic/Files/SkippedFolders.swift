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
        FileIndexPaths.root.appendingPathComponent("skipped-folders.json")
    }

    /// What a search of `root` skips. The built-in list alone when the changes
    /// can't be read.
    public static func list(forRoot root: URL) -> Set<String> {
        adjusted(FileCorpusBuilder.skipList(forRoot: root))
    }

    /// Every name skipped anywhere, the home-only ones included.
    public static func all() -> Set<String> {
        adjusted(FileCorpusBuilder.homeSkipList)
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
        if FileCorpusBuilder.homeSkipList.contains(name) {
            next.removed.insert(name)
        }
        try save(next)
    }

    static func changes() throws -> Changes {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return try copiedFromTheCatalog()
        }
        return try JSONDecoder().decode(Changes.self, from: data)
    }

    private static func adjusted(_ builtIn: Set<String>) -> Set<String> {
        guard let changes = try? changes() else { return builtIn }
        return builtIn.union(changes.added).subtracting(changes.removed)
    }

    private static func save(_ changes: Changes) throws {
        FileIndexPaths.prepare()
        try JSONEncoder().encode(changes).write(to: file, options: .atomic)
    }

    /// The index's catalog held these before this file did.
    private static func copiedFromTheCatalog() throws -> Changes {
        let source = FileIndexPaths.catalogFile
        // Opening a catalog that isn't there would create it.
        guard FileManager.default.fileExists(atPath: source.path) else {
            return Changes()
        }
        guard let stored = FileIndexCatalog(at: source)?.readSkipList(),
            stored.isComplete
        else {
            throw CocoaError(
                .fileReadUnknown, userInfo: [NSFilePathErrorKey: source.path]
            )
        }
        let changes = Changes(added: stored.added, removed: stored.removed)
        // A failed save still leaves the right answer, and the next read
        // copies again.
        try? save(changes)
        return changes
    }
}
