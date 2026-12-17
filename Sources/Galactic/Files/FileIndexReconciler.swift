import Foundation
import os

/// Rechecks the folders a host's sessions work in on a slow tick, so a change
/// the stream delivers late or never still reaches the index.
public actor FileIndexReconciler {

    public static let shared = FileIndexReconciler()

    /// How often the active folders are rechecked.
    public static var tickInterval: TimeInterval = 30

    /// Whether the tick runs on its own; a pass asked for by hand still runs.
    public static var isEnabled = true

    /// Stating stops once this is spent, so a round fits one tick while the
    /// folders' inodes are warm; at least one directory is stated a pass.
    static let statSecondsPerTick: TimeInterval = 0.15
    static let maxListingsPerTick = 64

    /// How long a directory found changed is stated every pass, ahead of the
    /// round.
    static let recentWindow: TimeInterval = 600

    /// How often a pass that found nothing and carried nothing is logged.
    static let quietLogInterval: TimeInterval = 60

    /// A shard's `walkedAt` is when it was published, not when its walk began.
    static let walkSlack: TimeInterval = 1_800

    /// What the reconciler checks one root's active folders against, copied off
    /// the store so it can be read here.
    struct View: Sendable {
        let root: String
        /// The active folders under `root`, relative to it.
        let folders: [String]
        let shards: [String: FileCorpus]
        let removed: [String: [UInt64]]
        /// The overlay: relative path to whether it is a directory.
        let added: [String: Bool]
        let walkedAt: [String: Date]
        let walking: Set<String>
        let skipList: Set<String>
        let exclusions: [String]
    }

    /// A directory's modification time, to the nanosecond.
    struct Stamp: Equatable, Sendable {
        let seconds: Int
        let nanoseconds: Int
    }

    /// What one pass did.
    struct Pass: Equatable, Sendable {
        var stated = 0
        var listed: [String] = []
        var created = 0
        var removed = 0
        var carried = 0
        /// Directories queued when a round began or a folder arrived.
        var built = 0
        var recent = 0
    }

    private struct Item: Sendable {
        let root: String
        let relative: String
        var stamp: Stamp?

        var path: String { root + "/" + relative }
    }

    private var folders: [String] = []
    private var lastCall: UInt64 = 0
    /// Each directory's time at the last pass that settled it, by path.
    private var stamps: [String: Stamp] = [:]
    private var toStat: [Item] = []
    private var toList: [Item] = []
    /// Folders named since the last pass, queued ahead of the round.
    private var fresh: Set<String> = []
    /// Directories a listing found changed, by path, with when.
    private var recent: [String: (item: Item, at: Date)] = [:]
    private var lastLogged: Date?
    private var loop: Task<Void, Never>?
    private var running: Task<Pass, Never>?
    private let log = FileIndexLog.shared

    private static let calls = OSAllocatedUnfairLock(initialState: UInt64(0))

    init() {}

    /// Numbers a host's call as it is made, so a later one wins the hop.
    nonisolated static func nextCall() -> UInt64 {
        calls.withLock { count in
            count += 1
            return count
        }
    }

    func setFolders(_ canonical: [String], call: UInt64) {
        guard call > lastCall else { return }
        lastCall = call
        let current = Array(Set(canonical)).sorted()
        fresh = fresh.union(Set(current).subtracting(folders)).intersection(current)
        folders = current
        let under = { (path: String) in
            current.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        stamps = stamps.filter { under($0.key) }
        recent = recent.filter { under($0.key) }
        toStat.removeAll { !under($0.path) }
        toList.removeAll { !under($0.path) }
        if folders.isEmpty {
            loop?.cancel()
            loop = nil
        } else if Self.isEnabled {
            startIfNeeded()
        }
    }

    var activeFolders: [String] { folders }

    /// Stop the tick and forget every folder, waiting for a pass underway.
    public func stop() async {
        let cadence = loop
        cadence?.cancel()
        loop = nil
        _ = await cadence?.value
        _ = await running?.value
        running = nil
        folders = []
        stamps = [:]
        toStat = []
        toList = []
        fresh = []
        recent = [:]
        lastLogged = nil
    }

    private func startIfNeeded() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(
                    nanoseconds: UInt64(Self.tickInterval * 1_000_000_000)
                )
                guard !Task.isCancelled, let self else { return }
                await self.tick()
            }
        }
        log.record(
            "reconcile",
            [("event", "started"), ("tick", "\(Int(Self.tickInterval))s")]
        )
    }

    /// One pass over the active folders, or only those under `root`; passes
    /// run one at a time.
    @discardableResult
    func tick(
        canonicalRoot root: String? = nil,
        statSeconds: TimeInterval = FileIndexReconciler.statSecondsPerTick,
        maxStats: Int = .max,
        maxListings: Int = FileIndexReconciler.maxListingsPerTick
    ) async -> Pass {
        let previous = running
        let next = Task {
            _ = await previous?.value
            let pass = await self.reconcile(
                only: root, statSeconds: statSeconds, maxStats: maxStats,
                maxListings: maxListings
            )
            return pass
        }
        running = next
        let pass = await next.value
        return pass
    }

    private func reconcile(
        only: String?, statSeconds: TimeInterval, maxStats: Int, maxListings: Int
    ) async -> Pass {
        var pass = Pass()
        let started = Self.uptime()
        let views = await FileCorpusStore.shared.reconcileViews(for: folders)
        let byRoot = Dictionary(
            views.filter { only == nil || $0.root == only }.map { ($0.root, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let considered = { (item: Item) in only == nil || item.root == only }
        let offered = { (item: Item) -> Bool in
            guard let view = byRoot[item.root] else { return false }
            return view.folders.contains {
                item.relative == $0 || item.relative.hasPrefix($0 + "/")
            }
        }
        toStat.removeAll { considered($0) && !offered($0) }
        toList.removeAll { considered($0) && !offered($0) }
        recent = recent.filter { !considered($0.value.item) || offered($0.value.item) }

        let sortedViews = byRoot.values.sorted { $0.root < $1.root }
        let isRoundOver = !toStat.contains(where: considered)
        var arrived: [Item] = []
        for view in sortedViews {
            var seen: Set<String> = []
            for folder in view.folders {
                let isFresh = fresh.remove(view.root + "/" + folder) != nil
                guard isRoundOver || isFresh else { continue }
                for relative in Self.directories(under: folder, in: view)
                where seen.insert(relative).inserted {
                    arrived.append(Item(root: view.root, relative: relative))
                }
            }
        }
        pass.built = arrived.count
        if isRoundOver {
            toStat += arrived
        } else if !arrived.isEmpty {
            let paths = Set(arrived.map(\.path))
            toStat.removeAll { paths.contains($0.path) }
            toStat = arrived + toStat
        }

        let statStarted = Self.uptime()
        let deadline = statStarted + UInt64(max(0, statSeconds) * 1_000_000_000)
        let now = Date()
        var waiting = Set(toList.map(\.path))
        var statBudget = maxStats
        for (path, entry) in recent where considered(entry.item) {
            guard now.timeIntervalSince(entry.at) < Self.recentWindow,
                let view = byRoot[entry.item.root]
            else {
                recent[path] = nil
                continue
            }
            guard statBudget > 0, Self.uptime() < deadline else { break }
            let shard = Self.shard(holdingChildrenOf: entry.item.relative)
            if view.walking.contains(shard) { continue }
            statBudget -= 1
            pass.stated += 1
            pass.recent += 1
            settle(entry.item, shard: shard, in: view, waiting: &waiting)
        }

        var roundStated = 0
        var carriedStats: [Item] = []
        for item in toStat {
            guard considered(item), statBudget > 0, let view = byRoot[item.root],
                roundStated == 0 || Self.uptime() < deadline
            else {
                carriedStats.append(item)
                continue
            }
            let shard = Self.shard(holdingChildrenOf: item.relative)
            if view.walking.contains(shard) { continue }
            statBudget -= 1
            roundStated += 1
            pass.stated += 1
            settle(item, shard: shard, in: view, waiting: &waiting)
        }
        toStat = carriedStats
        let statEnded = Self.uptime()

        var listBudget = maxListings
        var carriedListings: [Item] = []
        var found: [String: (created: [FileCorpusStore.Appearance], removed: [String])] = [:]
        for item in toList {
            guard considered(item), listBudget > 0, let view = byRoot[item.root]
            else {
                carriedListings.append(item)
                continue
            }
            listBudget -= 1
            guard let diff = Self.diff(item.relative, in: view) else { continue }
            pass.listed.append(item.path)
            stamps[item.path] = item.stamp
            recent[item.path] = (Item(root: item.root, relative: item.relative), now)
            found[item.root, default: ([], [])].created += diff.created
            found[item.root, default: ([], [])].removed += diff.removed
        }
        toList = carriedListings
        pass.carried = toStat.count + toList.count

        for (root, batch) in found where !batch.created.isEmpty || !batch.removed.isEmpty {
            pass.created += batch.created.count
            pass.removed += batch.removed.count
            await FileCorpusStore.shared.applyFiltered(
                created: batch.created, removed: batch.removed, canonicalRoot: root
            )
        }
        let isQuietDue = lastLogged.map {
            Date().timeIntervalSince($0) >= Self.quietLogInterval
        } ?? true
        if !pass.listed.isEmpty || pass.carried > 0 || isQuietDue {
            lastLogged = Date()
            log.record(
                "reconcile",
                [
                    ("event", "pass"),
                    ("roots", "\(byRoot.count)"),
                    ("built", "\(pass.built)"),
                    ("stated", "\(pass.stated)"),
                    ("recent", "\(pass.recent)"),
                    ("listed", "\(pass.listed.count)"),
                    ("created", "\(pass.created)"),
                    ("removed", "\(pass.removed)"),
                    ("carried", "\(pass.carried)"),
                    ("statSeconds", Self.seconds(from: statStarted, to: statEnded)),
                    ("seconds", Self.seconds(from: started, to: Self.uptime())),
                ]
            )
        }
        return pass
    }

    /// States one directory, queueing it for a listing if it changed.
    private func settle(
        _ item: Item, shard: String, in view: View, waiting: inout Set<String>
    ) {
        let path = item.path
        guard let stamp = Self.stamp(of: path) else {
            stamps[path] = nil
            recent[path] = nil
            return
        }
        guard isChanged(path, stamp: stamp, walkedAt: view.walkedAt[shard]) else {
            stamps[path] = stamp
            return
        }
        if waiting.insert(path).inserted {
            toList.append(Item(root: item.root, relative: item.relative, stamp: stamp))
        } else if let index = toList.firstIndex(where: { $0.path == path }) {
            toList[index].stamp = stamp
        }
    }

    private static func uptime() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    private static func seconds(from start: UInt64, to end: UInt64) -> String {
        String(format: "%.3f", Double(end &- start) / 1_000_000_000)
    }

    private func isChanged(_ path: String, stamp: Stamp, walkedAt: Date?) -> Bool {
        if let last = stamps[path] { return last != stamp }
        guard let walkedAt else { return true }
        return TimeInterval(stamp.seconds)
            >= walkedAt.timeIntervalSince1970 - Self.walkSlack
    }

    // MARK: - Reading the index and the disk

    /// The shard holding a directory's children: its first component.
    static func shard(holdingChildrenOf relative: String) -> String {
        String(relative.prefix { $0 != "/" })
    }

    static func stamp(of path: String) -> Stamp? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            return nil
        }
        return Stamp(
            seconds: Int(info.st_mtimespec.tv_sec),
            nanoseconds: Int(info.st_mtimespec.tv_nsec)
        )
    }

    private static func isRemoved(_ index: Int, in bits: [UInt64]?) -> Bool {
        guard let bits, index >> 6 < bits.count else { return false }
        return bits[index >> 6] & (1 << UInt64(index & 63)) != 0
    }

    /// The folder and every directory the index holds under it.
    static func directories(under folder: String, in view: View) -> [String] {
        var found = [folder]
        let shard = Self.shard(holdingChildrenOf: folder)
        let isExcluded = { (relative: String) in
            let path = view.root + "/" + relative
            return view.exclusions.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        if let corpus = view.shards[shard] {
            let bits = view.removed[shard]
            corpus.forEachEntry(in: corpus.range(underRelative: folder)) { index, bytes in
                guard corpus.isDirectory(at: index), !isRemoved(index, in: bits)
                else { return true }
                let relative = String(decoding: bytes, as: UTF8.self)
                if !isExcluded(relative) { found.append(relative) }
                return true
            }
        }
        for (relative, isDirectory) in view.added
        where isDirectory && relative.hasPrefix(folder + "/") && !isExcluded(relative) {
            found.append(relative)
        }
        return found
    }

    /// The names the index holds directly in `directory`.
    static func heldChildren(of directory: String, in view: View) -> Set<String> {
        var names: Set<String> = []
        let shard = Self.shard(holdingChildrenOf: directory)
        if let corpus = view.shards[shard] {
            let bits = view.removed[shard]
            let range = corpus.range(underRelative: directory)
            let prefix = directory.utf8.count + 1
            var next = range.lowerBound
            while next < range.upperBound {
                var jump: Int?
                corpus.forEachEntry(in: next..<range.upperBound) { index, bytes in
                    // `c-x` sorts between `c` and `c/`, so the jump over `c`'s
                    // contents is taken from inside them, never from `c`.
                    if let slash = (prefix..<bytes.count).first(where: { bytes[$0] == 0x2F }) {
                        let child = String(
                            decoding: UnsafeBufferPointer(rebasing: bytes[..<slash]),
                            as: UTF8.self
                        )
                        jump = max(corpus.range(underRelative: child).upperBound, index + 1)
                        return false
                    }
                    let name = String(
                        decoding: UnsafeBufferPointer(rebasing: bytes[prefix...]),
                        as: UTF8.self
                    )
                    let skipped = corpus.isDirectory(at: index) && view.skipList.contains(name)
                    if !skipped, !isRemoved(index, in: bits) { names.insert(name) }
                    return true
                }
                guard let jump else { break }
                next = jump
            }
        }
        let beneath = directory + "/"
        for (relative, isDirectory) in view.added where relative.hasPrefix(beneath) {
            let name = String(relative.dropFirst(beneath.count))
            guard !name.contains("/"), !(isDirectory && view.skipList.contains(name))
            else { continue }
            names.insert(name)
        }
        return names
    }

    /// What is on disk in `directory` and not in the index, and the reverse;
    /// nil when it can't be compared.
    static func diff(_ directory: String, in view: View)
        -> (created: [FileCorpusStore.Appearance], removed: [String])?
    {
        let shard = Self.shard(holdingChildrenOf: directory)
        guard view.shards[shard] != nil, !view.walking.contains(shard) else { return nil }
        var refused = false
        let listing = FileCorpusBuilder.build(
            root: URL(fileURLWithPath: view.root), subtree: directory, depthCap: 0,
            skipping: view.skipList, onRefused: { _, _ in refused = true }
        )
        guard !refused else { return nil }
        let held = heldChildren(of: directory, in: view)
        let prefix = directory.utf8.count + 1
        var onDisk: Set<String> = []
        var created: [FileCorpusStore.Appearance] = []
        listing.forEachEntry(in: 0..<listing.entryCount) { index, bytes in
            guard bytes.count > prefix else { return true }
            let name = String(
                decoding: UnsafeBufferPointer(rebasing: bytes[prefix...]), as: UTF8.self
            )
            onDisk.insert(name)
            if !held.contains(name) {
                created.append(
                    FileCorpusStore.Appearance(
                        path: view.root + "/" + directory + "/" + name,
                        modified: listing.modified(at: index),
                        isDirectory: listing.isDirectory(at: index)
                    )
                )
            }
            return true
        }
        let removed = held.subtracting(onDisk).sorted().map {
            view.root + "/" + directory + "/" + $0
        }
        return (created, removed)
    }
}
