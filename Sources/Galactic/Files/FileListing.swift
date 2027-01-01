import Foundation
import os

/// One folder's files, read when someone searches and dropped afterwards.
///
/// Nearest folders first, so a read cut short holds the files nearest the
/// top. Folders it didn't reach are kept, and a later read goes on from them:
/// those whose path holds the words someone typed, or all of them.
@MainActor
final class FileListing {
    enum Reading { case none, top, named, everything }

    /// The entries a worker gathers before they're a piece, and the bytes of a
    /// folder one system call reads.
    struct Sizes: Equatable, Sendable {
        var piece = 16_384
        var buffer = 128 * 1024
    }

    let root: String  // canonical
    let skipped: Set<String>
    private(set) var slices: [FileMatcher.Slice] = []
    private(set) var entryCount = 0
    private(set) var levelsRead = 0
    private(set) var hasUnread = true
    private(set) var reading = Reading.none
    var onChange: () -> Void = {}

    private let queue = DispatchQueue(
        label: "com.kellyredding.galactic.file-listing", qos: .userInitiated)
    private let walk: FolderWalk
    private let timeLimit: TimeInterval
    private var cancellation = FileMatcher.Cancellation()
    private var readNumber = 0
    private var named: [String] = []

    /// `skipping`, `timeLimit` and `sizes` are for tests.
    init(
        root: URL, skipping: Set<String>? = nil, timeLimit: TimeInterval = 2,
        sizes: Sizes = Sizes()
    ) {
        self.root = FilePaths.canonical(root)
        self.skipped = skipping ?? SkippedFolders.list(forRoot: root)
        self.timeLimit = timeLimit
        walk = FolderWalk(root: self.root, skipping: skipped, sizes: sizes)
    }

    /// A dropped listing has nothing left to read for.
    deinit { cancellation.cancel() }

    func readTop() { start(.top, words: [], limit: timeLimit) }
    func readEverything() { start(.everything, words: [], limit: nil) }

    /// Go into the unread folders whose path holds all of these words, once
    /// the first read is over. The same words again do nothing.
    func readFolders(named words: [String]) {
        guard words != named else { return }
        named = words
        goIntoNamedFolders()
    }

    /// Keeps what was read. The rest stays unread.
    func stop() { cancellation.cancel() }

    /// Every word but the last, or the only one.
    nonisolated static func folderWords(in query: String) -> [String] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return words.count > 1 ? Array(words.dropLast()) : words
    }

    private func goIntoNamedFolders() {
        guard !named.isEmpty, reading == .none || reading == .named else { return }
        start(.named, words: named, limit: timeLimit)
    }

    private func start(_ next: Reading, words: [String], limit: TimeInterval?) {
        guard hasUnread else { return }
        cancellation.cancel()
        let cancellation = FileMatcher.Cancellation()
        self.cancellation = cancellation
        readNumber += 1
        let number = readNumber
        reading = next
        let began = DispatchTime.now()
        // Holds the listing weakly, so a read never keeps a dropped one alive.
        let publish: @Sendable (FolderWalk.Update) -> Void = { [weak self] update in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.take(update, from: number, began: began) }
            }
        }
        queue.async { [walk] in
            walk.read(
                foldersNaming: words, for: limit, cancellation: cancellation,
                publish: publish)
        }
        onChange()
    }

    private func take(_ update: FolderWalk.Update, from number: Int, began: DispatchTime) {
        switch update {
        case .found(let pieces):
            keep(pieces)
        case .finished(let pieces, let levels, let isUnreadLeft):
            keep(pieces)
            // A read replaced by a newer one leaves the state to that one.
            guard number == readNumber else {
                if pieces.isEmpty { return }
                break
            }
            levelsRead = levels
            hasUnread = isUnreadLeft
            let finished = reading
            reading = .none
            let elapsed = (DispatchTime.now().uptimeNanoseconds - began.uptimeNanoseconds) / 1_000_000
            GalacticLog.debug(
                "file-listing",
                "\(root): \(finished) read, \(entryCount) entries, \(levels) levels, "
                    + "\(isUnreadLeft ? "folders left" : "nothing left"), \(elapsed) ms")
            // A stopped read is not followed by another.
            if finished == .top, !cancellation.isCancelled { goIntoNamedFolders() }
        }
        onChange()
    }

    /// Kept whichever read found them: their folders count as read.
    private func keep(_ pieces: [FileCorpus]) {
        slices += pieces.map { FileMatcher.Slice(corpus: $0) }
        entryCount += pieces.reduce(0) { $0 + $1.entryCount }
    }
}

/// The reading itself. Used only on its listing's queue, one read at a time,
/// and `unread` and `levelsRead` are only touched there.
private final class FolderWalk: @unchecked Sendable {
    enum Update {
        case found([FileCorpus])
        case finished([FileCorpus], levelsRead: Int, isUnreadLeft: Bool)
    }

    /// One worker's own, which it takes out of the lock while it reads.
    private struct Worker {
        var writer = FileCorpusWriter()
        var folders: [String] = []
    }

    /// Pieces not yet published, and when the last ones were.
    private struct Outbox {
        private var pieces: [FileCorpus] = []
        private var published = DispatchTime.now()

        var isDue: Bool { DispatchTime.now() >= published + .milliseconds(150) }

        mutating func add(_ piece: FileCorpus) { pieces.append(piece) }

        mutating func take() -> [FileCorpus] {
            defer {
                pieces = []
                published = .now()
            }
            return pieces
        }
    }

    private static let workers = min(
        8, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
    private let root: String
    private let skipped: Set<String>
    private let sizes: FileListing.Sizes
    /// Relative paths. The empty one is the root itself.
    private var unread = [""]
    private var levelsRead = 0
    /// Folders reached through a link, and the root: the only way to loop.
    private let visited: OSAllocatedUnfairLock<Set<DeviceInode>>

    init(root: String, skipping: Set<String>, sizes: FileListing.Sizes) {
        self.root = root
        skipped = skipping
        self.sizes = sizes
        visited = OSAllocatedUnfairLock(
            initialState: Set([DeviceInode(path: root)].compactMap { $0 }))
    }

    func read(
        foldersNaming words: [String], for limit: TimeInterval?,
        cancellation: FileMatcher.Cancellation,
        publish: @escaping @Sendable (Update) -> Void
    ) {
        let deadline = limit.map { DispatchTime.now() + $0 } ?? .distantFuture
        let isTop = unread == [""]
        var level: [String] = []
        var left: [String] = []
        for folder in unread {
            let path = folder.lowercased()
            if words.allSatisfy({ path.contains($0) }) {
                level.append(folder)
            } else {
                left.append(folder)
            }
        }
        // One writer per worker, kept across levels, so a small level doesn't
        // cost a piece of its own.
        let workers = OSAllocatedUnfairLock(
            initialState: [Worker](repeating: Worker(), count: Self.workers))
        let outbox = OSAllocatedUnfairLock(initialState: Outbox())
        while !level.isEmpty {
            let count = level.count
            let (taken, children) = readLevel(
                level, by: workers, until: deadline, cancellation: cancellation,
                outbox: outbox, publish: publish)
            left += level[taken...]
            level = children
            if isTop, taken == count { levelsRead += 1 }
            if level.isEmpty || cancellation.isCancelled || DispatchTime.now() >= deadline {
                break
            }
            if outbox.withLock({ $0.isDue }) {
                flush(workers, into: outbox)
                let pieces = outbox.withLock { $0.take() }
                if !pieces.isEmpty { publish(.found(pieces)) }
            }
        }
        unread = left + level
        flush(workers, into: outbox)
        publish(
            .finished(
                outbox.withLock { $0.take() }, levelsRead: levelsRead,
                isUnreadLeft: !unread.isEmpty))
    }

    /// Reads folders from the front of `level` until they or the time run out,
    /// or the read is cancelled. `taken` is how many were read.
    private func readLevel(
        _ level: [String], by workers: OSAllocatedUnfairLock<[Worker]>,
        until deadline: DispatchTime,
        cancellation: FileMatcher.Cancellation,
        outbox: OSAllocatedUnfairLock<Outbox>,
        publish: @escaping @Sendable (Update) -> Void
    ) -> (taken: Int, children: [String]) {
        let next = OSAllocatedUnfairLock(initialState: 0)
        DispatchQueue.concurrentPerform(iterations: min(Self.workers, level.count)) { number in
            // Off, or reading a folder downloads cloud files. Put back after,
            // because the thread is borrowed from a shared pool.
            let policy = getiopolicy_np(
                IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
            setiopolicy_np(
                IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
            defer {
                setiopolicy_np(
                    IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, policy)
            }

            var worker = workers.withLock { all -> Worker in
                defer { all[number] = Worker() }
                return all[number]
            }
            let buffer = UnsafeMutableRawPointer.allocate(
                byteCount: sizes.buffer, alignment: 8)
            defer { buffer.deallocate() }

            repeat {
                guard !cancellation.isCancelled else { break }
                // An index is taken only to be read, which is what splits the
                // level exactly into read and unread.
                let index = next.withLock { taken -> Int in
                    defer { taken += 1 }
                    return taken
                }
                guard index < level.count else { break }
                list(level[index], into: &worker, buffer: buffer)
                // A full writer becomes a piece at once, so a long level
                // shows progress.
                guard worker.writer.count >= sizes.piece else { continue }
                let piece = worker.writer.finish(root: root)
                worker.writer = FileCorpusWriter()
                let due = outbox.withLock { box -> [FileCorpus] in
                    box.add(piece)
                    return box.isDue ? box.take() : []
                }
                if !due.isEmpty { publish(.found(due)) }
            } while DispatchTime.now() < deadline

            let done = worker
            workers.withLock { $0[number] = done }
        }
        let children = workers.withLock { all -> [String] in
            defer { for number in all.indices { all[number].folders = [] } }
            return all.flatMap(\.folders)
        }
        return (min(next.withLock { $0 }, level.count), children)
    }

    /// Turns what each worker still holds into a piece.
    private func flush(
        _ workers: OSAllocatedUnfairLock<[Worker]>,
        into outbox: OSAllocatedUnfairLock<Outbox>
    ) {
        DispatchQueue.concurrentPerform(iterations: Self.workers) { number in
            let writer = workers.withLock { all -> FileCorpusWriter in
                defer { all[number].writer = FileCorpusWriter() }
                return all[number].writer
            }
            guard writer.count > 0 else { return }
            let piece = writer.finish(root: root)
            outbox.withLock { $0.add(piece) }
        }
    }

    /// Adds one folder's entries to the worker, and the folders to go into next.
    /// A folder that won't open is passed over.
    private func list(
        _ folder: String, into worker: inout Worker, buffer: UnsafeMutableRawPointer
    ) {
        let directory = folder.isEmpty ? root : root + "/" + folder
        let descriptor = open(directory, O_RDONLY, 0)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr =
            attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_DEVID)
            | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_MODTIME)
            | attrgroup_t(ATTR_CMN_FLAGS)
        let parent = Array(folder.utf8)

        while true {
            let returned = getattrlistbulk(
                descriptor, &request, buffer, sizes.buffer,
                UInt64(FSOPT_PACK_INVAL_ATTRS)
            )
            if returned <= 0 { break }

            var cursor = UnsafeRawPointer(buffer)
            for _ in 0..<returned {
                let entry = Entry(cursor)
                cursor = cursor.advanced(by: entry.length)
                guard let name = entry.name, !entry.nameIsDot else { continue }

                // Cloud-only: going in would be a download.
                if entry.flags & UInt32(SF_DATALESS) != 0 { continue }

                let isDirectory = entry.objectType == UInt32(VDIR.rawValue)
                let isLink = entry.objectType == UInt32(VLNK.rawValue)

                // Only folders and links pay for a name as a `String`.
                var text = ""
                if isDirectory || isLink {
                    if entry.flags & UInt32(SF_FIRMLINK) != 0 { continue }
                    text = String(decoding: name, as: UTF8.self)
                    if skipped.contains(text) { continue }
                }

                var childIsDirectory = isDirectory
                var linkIdentity: DeviceInode?
                if isLink {
                    var resolved = stat()
                    let childPath = directory + "/" + text
                    guard stat(childPath, &resolved) == 0 else { continue }
                    childIsDirectory = resolved.st_mode & S_IFMT == S_IFDIR
                    if childIsDirectory,
                        Self.leadsBackUp(link: childPath, in: directory)
                    {
                        continue
                    }
                    linkIdentity = DeviceInode(
                        device: resolved.st_dev, inode: resolved.st_ino
                    )
                }

                worker.writer.add(
                    parent: parent[...],
                    name: name,
                    modified: entry.modified,
                    isDirectory: childIsDirectory
                )

                guard childIsDirectory else { continue }
                if let linkIdentity,
                    !visited.withLock({ $0.insert(linkIdentity).inserted })
                {
                    continue
                }
                worker.folders.append(
                    String(decoding: worker.writer.lastEntryBytes, as: UTF8.self))
            }
        }
    }

    /// Whether a link points at the folder it sits in, or one above it.
    ///
    /// Left out altogether: Crystal puts such a `lib` link inside every installed
    /// shard, and it adds nothing. A link to somewhere else is followed.
    private static func leadsBackUp(link: String, in directory: String) -> Bool {
        let target = FilePaths.canonical(URL(fileURLWithPath: link))
        let parent = FilePaths.canonical(URL(fileURLWithPath: directory))
        return parent == target || FilePaths.relative(parent, under: target) != nil
    }

    /// One entry as `getattrlistbulk` packed it.
    ///
    /// Read through `loadUnaligned` rather than a mirrored C struct: the kernel
    /// packs attributes in bit order, and one padding byte off reads plausible
    /// nonsense.
    private struct Entry {
        let length: Int
        /// The raw name bytes: a `String` per file in the tree costs too much.
        let name: UnsafeRawBufferPointer?
        let nameIsDot: Bool
        let device: Int32
        let objectType: UInt32
        let modified: Date?
        let flags: UInt32

        init(_ base: UnsafeRawPointer) {
            length = Int(base.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            // 4: attribute_set_t returned (five bitmaps).
            let nameOffset = base.loadUnaligned(
                fromByteOffset: 24, as: Int32.self
            )
            let nameLength = base.loadUnaligned(
                fromByteOffset: 28, as: UInt32.self
            )
            if nameLength > 1 {
                let bytes = base.advanced(by: 24 + Int(nameOffset))
                let view = UnsafeRawBufferPointer(
                    start: bytes, count: Int(nameLength) - 1
                )
                name = view
                nameIsDot =
                    (view.count == 1 && view[0] == 0x2E)
                    || (view.count == 2 && view[0] == 0x2E && view[1] == 0x2E)
            } else {
                name = nil
                nameIsDot = true
            }
            device = base.loadUnaligned(fromByteOffset: 32, as: Int32.self)
            objectType = base.loadUnaligned(fromByteOffset: 36, as: UInt32.self)
            let seconds = base.loadUnaligned(fromByteOffset: 40, as: Int64.self)
            modified = seconds > 0
                ? Date(timeIntervalSince1970: TimeInterval(seconds)) : nil
            flags = base.loadUnaligned(fromByteOffset: 56, as: UInt32.self)
        }
    }
}

/// A directory's identity, which is what a cycle guard has to compare: two paths
/// reach the same directory whenever a symlink is involved.
private struct DeviceInode: Hashable {
    /// `dev_t` is signed and a high bit is ordinary, so converting it through
    /// `UInt32` traps.
    let device: dev_t
    let inode: UInt64

    init(device: dev_t, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}
