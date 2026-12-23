import Foundation

/// What a search says about how far it has read.
enum FileListingText {

    /// The right side of the picker's header, or nil for nothing.
    ///
    /// - Parameter levelsRead: the levels finished, when the read stopped short.
    static func header(isReading: Bool, count: Int, levelsRead: Int?) -> String? {
        if isReading {
            return count > 0 ? "reading… \(count.formatted())" : "reading…"
        }
        guard let levelsRead else { return nil }
        return levelsRead == 1
            ? "top level read" : "top \(levelsRead) levels read"
    }

    /// - Parameter root: a canonical path.
    static func searchDeeper(in root: String) -> String {
        // Shortened by the rule the root field uses, so the two agree.
        var field = FileRootField()
        field.reset(to: URL(fileURLWithPath: root, isDirectory: true))
        return "Search deeper in \(field.text)"
    }

    static func stop(read count: Int) -> String {
        "Stop · \(count.formatted()) read"
    }
}
