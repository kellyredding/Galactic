import Foundation

/// Runs a literal text search over every file under a root.
///
/// ### Where the files come from
///
/// The list comes from the same reading as the picker's, a `FileListing` made
/// for this run and dropped with it, and not from `.gitignore`. Two sources
/// would let one root give two answers. The reading passes over the skipped
/// folders and cloud-only files, and the run carries `skippedNames` so a header
/// can say so rather than leaving a reader to infer that their `log/` folder
/// has no matches.
///
/// A folder too wide to list in time is searched near its top only, and the run
/// says so. A deeper search lists and reads all of it.
///
/// ### The shape of the work
///
/// List, then scan, both off the main actor. The swapped cancellation flag and
/// the bounded worker count are copied from the picker's matcher rather than
/// reinvented: four measured main-actor stalls in this subsystem were fixed
/// into that shape.
@MainActor
public final class FileSearchEngine {

    public static let shared = FileSearchEngine()

    /// Internal so tests can drive an instance without disturbing the
    /// singleton every other test shares. Hosts use `shared`.
    init() {}

    /// Replaced by tests, to cut a read short.
    var makeListing: (URL) -> FileListing = { FileListing(root: $0) }

    /// What bounds a run.
    ///
    /// Three caps on what is found rather than one. A single total would let
    /// one pathological file — a minified bundle, a lockfile, a vendored blob —
    /// spend the whole budget and push every other file out of the results,
    /// which looks like "no other matches" rather than like a cap.
    public struct Limits: Equatable, Sendable {
        public var totalMatches: Int
        public var matchesPerFile: Int
        public var bytesPerFile: Int
        /// How long files are read for when the folder was cut short.
        public var secondsReading: TimeInterval

        public init(
            totalMatches: Int = 2_000,
            matchesPerFile: Int = 50,
            bytesPerFile: Int = 2_000_000,
            secondsReading: TimeInterval = 5
        ) {
            self.totalMatches = totalMatches
            self.matchesPerFile = matchesPerFile
            self.bytesPerFile = bytesPerFile
            self.secondsReading = secondsReading
        }

        public static let `default` = Limits()
    }

    /// How far a run has got: the folder being listed, then its files read.
    public enum Progress: Equatable {
        case listing(Int)
        case reading(Int, of: Int)
    }

    /// Whether a run is in flight. Read by a presenter, which owns the
    /// published copy — the engine has no view and nothing observes it.
    public private(set) var isSearching = false

    private var listing: FileListing?
    private var task: Task<Void, Never>?
    private var cancellation = FileMatcher.Cancellation()
    private var onProgress: (Progress) -> Void = { _ in }

    /// Run a search, cancelling whatever was already running. `deeper` lists
    /// the whole folder, however long that takes.
    public func search(
        query: FileSearchQuery,
        root: URL,
        deeper: Bool = false,
        limits: Limits = .default,
        onProgress: @escaping (Progress) -> Void = { _ in },
        onFinished: @escaping (FileSearchRun) -> Void
    ) {
        cancel()

        // Swapped rather than set. Cancelling the task alone stops the *await*
        // and not the loop, which is how one walk once became sixty-three
        // overlapping passes; poisoning the old flag and installing a fresh one
        // means a late run cannot land on a newer query either.
        let cancellation = FileMatcher.Cancellation()
        self.cancellation = cancellation
        self.onProgress = onProgress
        isSearching = true

        let listing = makeListing(root)
        self.listing = listing
        listing.onChange = { [weak self, weak listing] in
            guard let self, let listing, self.listing === listing else { return }
            guard listing.reading == .none else {
                self.onProgress(.listing(listing.entryCount))
                return
            }
            self.listing = nil
            self.searchFiles(
                of: listing, query: query, limits: limits,
                cancellation: cancellation, onFinished: onFinished
            )
        }
        if deeper { listing.readEverything() } else { listing.readTop() }
    }

    public func cancel() {
        cancellation.cancel()
        listing?.stop()
        listing = nil
        task?.cancel()
        task = nil
        isSearching = false
    }

    private func searchFiles(
        of listing: FileListing,
        query: FileSearchQuery,
        limits: Limits,
        cancellation: FileMatcher.Cancellation,
        onFinished: @escaping (FileSearchRun) -> Void
    ) {
        let slices = listing.slices
        let root = listing.root
        let skipped = listing.skipped
        let isWhole = !listing.hasUnread
        let report: @Sendable (Int, Int) -> Void = { [weak self] read, total in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard !cancellation.isCancelled else { return }
                    self?.onProgress(.reading(read, of: total))
                }
            }
        }

        task = Task { [weak self] in
            let run = await Task.detached(priority: .userInitiated) {
                Self.run(
                    query: query,
                    slices: slices,
                    root: root,
                    skipped: skipped,
                    isWhole: isWhole,
                    limits: limits,
                    cancellation: cancellation,
                    onBatch: report
                )
            }.value

            guard !Task.isCancelled, !cancellation.isCancelled else { return }
            self?.isSearching = false
            onFinished(run)
        }
    }

    // MARK: - Off the main actor

    /// `isWhole` is false when the listing left folders unread. `onBatch` is
    /// told how many of the listed files have been gone through.
    nonisolated static func run(
        query: FileSearchQuery,
        slices: [FileMatcher.Slice],
        root: String,
        skipped: Set<String>,
        isWhole: Bool,
        limits: Limits,
        cancellation: FileMatcher.Cancellation,
        onBatch: (_ read: Int, _ total: Int) -> Void = { _, _ in }
    ) -> FileSearchRun {
        let needle = Array(query.text.utf8)
        func nothing() -> FileSearchRun {
            FileSearchRun(
                query: query, root: root, files: [], filesConsidered: 0,
                filesScanned: 0, matchCount: 0, truncation: nil,
                skippedNames: skipped.sorted(), coversWholeFolder: isWhole
            )
        }
        guard !needle.isEmpty else { return nothing() }

        let paths = ordered(
            collectPaths(slices: slices, cancellation: cancellation),
            nearestFirst: !isWhole
        )
        guard !cancellation.isCancelled else { return nothing() }

        // Batched, in order, stopping as soon as the cap is reached.
        //
        // Scanning everything and capping afterwards read all 54,200 files of a
        // project to report the first 2,000 matches of 2,003 — the cap bounded
        // the *output* and not the work. Batching bounds both.
        //
        // Order is what makes early termination honest: a batch is a
        // contiguous run of the ordered paths, so a truncated result is always
        // a prefix of that order and never a race between workers. Letting
        // workers stop on a shared counter would have been faster still and
        // would have made the result depend on which thread got there first.
        // The time limit is looked at between batches for the same reason.
        let batchSize = max(512, 256 * ProcessInfo.processInfo.activeProcessorCount)
        let deadline = DispatchTime.now() + limits.secondsReading
        var files: [FileSearchFileResult] = []
        var matchCount = 0
        var scanned = 0
        var hitFileCap = false
        var truncation: FileSearchRun.Truncation?
        var offset = 0

        while offset < paths.count {
            if cancellation.isCancelled { return nothing() }
            if !isWhole, offset > 0, DispatchTime.now() >= deadline { break }
            let end = min(offset + batchSize, paths.count)
            let outcomes = scan(
                paths: Array(paths[offset..<end]), root: root, query: query,
                needle: needle, limits: limits, cancellation: cancellation
            )
            scanned += outcomes.scanned
            onBatch(end, paths.count)

            for result in outcomes.results {
                if matchCount >= limits.totalMatches {
                    truncation = .matchCap(limits.totalMatches)
                    break
                }
                files.append(result)
                matchCount += result.matchCount
                if result.wasTruncated { hitFileCap = true }
            }
            if truncation != nil { break }
            offset = end
        }

        if truncation == nil, hitFileCap {
            truncation = .fileCap(limits.matchesPerFile)
        }
        // Read nearest first, shown in file order.
        if !isWhole { files.sort { $0.path < $1.path } }

        return FileSearchRun(
            query: query,
            root: root,
            files: files,
            // Every file listed, whether or not the run reached it. A capped
            // run says so through `truncation`; overstating the denominator
            // here would be the second lie.
            filesConsidered: paths.count,
            filesScanned: scanned,
            matchCount: matchCount,
            truncation: truncation,
            skippedNames: skipped.sorted(),
            coversWholeFolder: isWhole
        )
    }

    /// By path, or nearest first when the folder was cut short, so what is
    /// read before time runs out is what lies nearest the top.
    nonisolated static func ordered(_ paths: [String], nearestFirst: Bool) -> [String] {
        guard nearestFirst else { return paths.sorted() }
        let slash = UInt8(ascii: "/")
        return paths
            .map { (path: String) -> (depth: Int, path: String) in
                (path.utf8.reduce(0) { $1 == slash ? $0 + 1 : $0 }, path)
            }
            .sorted { ($0.depth, $0.path) < ($1.depth, $1.path) }
            .map(\.path)
    }

    /// Every file path under the root, once, as the slices hold them.
    ///
    /// One sequential `forEachEntry` pass per slice. **Not** `relativePath(at:)`
    /// per index: that seeks to the entry's restart point and replays up to 64
    /// front-coded entries, so per-index access is roughly thirty-two times the
    /// decode work of walking the range once. The same lesson is recorded on
    /// `FileCorpus.firstIndex(atOrAfter:)`, where the naive form cost "roughly
    /// twelve hundred decodes" a path.
    private nonisolated static func collectPaths(
        slices: [FileMatcher.Slice],
        cancellation: FileMatcher.Cancellation
    ) -> [String] {
        var paths: [String] = []
        for slice in slices {
            if cancellation.isCancelled { return [] }
            let corpus = slice.corpus
            let range = slice.range ?? 0..<corpus.entryCount
            let prefix = corpus.root
            corpus.forEachEntry(in: range) { index, bytes in
                if cancellation.isCancelled { return false }
                guard !corpus.isDirectory(at: index),
                    !slice.isRemoved(index)
                else { return true }
                let relative = String(decoding: bytes, as: UTF8.self)
                paths.append(prefix + "/" + relative)
                return true
            }
        }
        return paths
    }

    private nonisolated static func scan(
        paths: [String],
        root: String,
        query: FileSearchQuery,
        needle: [UInt8],
        limits: Limits,
        cancellation: FileMatcher.Cancellation
    ) -> (results: [FileSearchFileResult], scanned: Int) {
        guard !paths.isEmpty else { return ([], 0) }

        let workers = min(
            8, max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        )
        // Deliberately not every core: this runs while a reader is typing on a
        // laptop, and the picker's matcher made the same choice for the same
        // reason.
        let chunkSize = max(1, (paths.count + workers - 1) / workers)
        let chunkCount = (paths.count + chunkSize - 1) / chunkSize

        var slots = [[FileSearchFileResult]](
            repeating: [], count: chunkCount
        )
        var scannedPerSlot = [Int](repeating: 0, count: chunkCount)

        slots.withUnsafeMutableBufferPointer { slotBuffer in
            scannedPerSlot.withUnsafeMutableBufferPointer { scannedBuffer in
                let slotBase = slotBuffer.baseAddress!
                let scannedBase = scannedBuffer.baseAddress!

                DispatchQueue.concurrentPerform(iterations: chunkCount) {
                    chunk in
                    // First statement on every worker thread. The policy
                    // defaults to *on*, and under it reading a home directory
                    // downloads the user's entire cloud storage. Per thread, so
                    // it is asserted by whoever is reading rather than assumed
                    // from somewhere else.
                    setiopolicy_np(
                        IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
                        IOPOL_SCOPE_THREAD,
                        IOPOL_MATERIALIZE_DATALESS_FILES_OFF
                    )

                    let start = chunk * chunkSize
                    let end = min(start + chunkSize, paths.count)
                    guard start < end else { return }

                    // One buffer per worker, reused for every file it reads.
                    // Allocating per file was measured at roughly a
                    // millisecond a file across a 612,221-file run — the read
                    // is not the cost, the setup around it is.
                    let scratch = UnsafeMutableBufferPointer<UInt8>
                        .allocate(capacity: limits.bytesPerFile)
                    defer { scratch.deallocate() }

                    var local: [FileSearchFileResult] = []
                    var scanned = 0
                    for path in paths[start..<end] {
                        if cancellation.isCancelled { break }
                        switch searchOne(
                            path: path, root: root, query: query,
                            needle: needle, limits: limits,
                            scratch: scratch, cancellation: cancellation
                        ) {
                        case .skipped:
                            continue
                        case .scannedNoMatch:
                            scanned += 1
                        case .matched(let result):
                            scanned += 1
                            local.append(result)
                        }
                    }
                    (slotBase + chunk).pointee = local
                    (scannedBase + chunk).pointee = scanned
                }
            }
        }

        return (slots.flatMap { $0 }, scannedPerSlot.reduce(0, +))
    }

    /// Search one file.
    ///
    /// The three outcomes are named rather than collapsed into an optional,
    /// because the middle one carries information: a file read and found empty
    /// is what lets the header say how many files were actually looked at
    /// rather than how many were listed.
    private nonisolated static func searchOne(
        path: String,
        root: String,
        query: FileSearchQuery,
        needle: [UInt8],
        limits: Limits,
        scratch: UnsafeMutableBufferPointer<UInt8>,
        cancellation: FileMatcher.Cancellation
    ) -> FileSearchOutcome {
        // Raw `stat`, not `ReaderFile.stat`. That one goes through
        // `FileManager.attributesOfItem`, which builds a dictionary of about
        // fifteen keys per call — correct for the one file a reader chose, and
        // measured at roughly a millisecond a file when asked six hundred
        // thousand times. Regular files only: the list holds symlinks, and a
        // symlink to a directory would otherwise be opened and read as one.
        var info = stat()
        guard path.withCString({ stat($0, &info) }) == 0,
            (info.st_mode & S_IFMT) == S_IFREG
        else { return .skipped }

        // Size before any read. A cap checked afterwards has already paid the
        // cost it exists to avoid — `ReaderFile.load`'s own argument.
        let size = Int(info.st_size)
        guard size > 0, size <= limits.bytesPerFile else { return .skipped }

        // A listed path is a claim rather than a guarantee: a file can go away
        // between the listing and the read. That is a skip, not an error — a
        // run that failed because one file moved would be useless.
        let descriptor = path.withCString { open($0, O_RDONLY) }
        guard descriptor >= 0 else { return .skipped }
        defer { close(descriptor) }

        var filled = 0
        while filled < size {
            let got = read(
                descriptor, scratch.baseAddress! + filled, size - filled
            )
            if got <= 0 { break }
            filled += got
        }
        guard filled > 0 else { return .skipped }

        let bytes = UnsafeBufferPointer<UInt8>(
            start: scratch.baseAddress, count: filled
        )
        guard FileSearchScanner.isProbablyText(bytes) else { return .skipped }

        let found = FileSearchScanner.matchOffsets(
            in: bytes,
            needle: needle,
            isCaseSensitive: query.isCaseSensitive,
            limit: limits.matchesPerFile,
            isCancelled: { cancellation.isCancelled }
        )
        guard !found.offsets.isEmpty else { return .scannedNoMatch }

        let blocks = FileSearchScanner.lines(
            in: bytes,
            matchOffsets: found.offsets,
            needleLength: needle.count,
            contextLines: query.contextLines
        )
        return .matched(
            FileSearchFileResult(
                path: path,
                relativePath: FilePaths.relativePath(
                    of: URL(fileURLWithPath: path),
                    under: URL(fileURLWithPath: root)
                ) ?? path,
                matchCount: found.offsets.count,
                blocks: blocks,
                wasTruncated: found.wasTruncated
            )
        )
    }
}

/// What became of one file.
///
/// `skipped` is binary, oversized, or gone; `scannedNoMatch` was read and held
/// nothing. Keeping them apart is what makes "searched N of M files" true.
private enum FileSearchOutcome {
    case skipped
    case scannedNoMatch
    case matched(FileSearchFileResult)
}
