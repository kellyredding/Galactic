import Foundation
import CoreServices

/// Watches a root and keeps its index current.
///
/// ### One live stream, and why that number matters
///
/// FSEvents is recursive by construction, and every published failure mode is
/// about the number of *streams* rather than the number of files —
/// `FSEventStreamStart` begins failing somewhere around five hundred
/// concurrent streams. So a root gets one live stream covering everything
/// beneath it, never one per shard. A second lives only while a launch reads
/// back its history.
///
/// ### Why the history has a stream of its own
///
/// A stream given a starting point sends its history before anything new (read
/// from the header), so the live stream starts from now and never waits on it.
///
/// ### The callback returns immediately, and that is not a style preference
///
/// The kernel discards a non-Apple watcher's **entire** event queue once it is
/// three quarters full, and Apple's own services are exempt through private
/// entitlements no third party can obtain. There is no backpressure to
/// negotiate: the only defence is to take the batch, hand it off, and get out.
/// Everything expensive happens after the callback has returned.
///
/// ### Created or removed is asked of the file system, not of the flags
///
/// `ItemCreated` and `ItemRemoved` can both be set on one path, events for a
/// rename can arrive out of order, and Apple's own guidance is that an event
/// means "look here" rather than "this happened". Asking whether the path
/// exists now is both simpler and more truthful — and it handles a rename
/// exactly right, because the old path stops existing and the new one starts.
/// It is also what makes a path both streams report harmless: each delivery
/// says what is true when it is read, so applying it twice changes nothing.
public final class FileIndexWatcher: @unchecked Sendable {

    /// Two seconds, deferred: the first change after a quiet spell starts the
    /// timer and everything inside it lands as one group (read from the header).
    public static let latency: CFTimeInterval = 2

    /// The live stream's flags. No history is asked of it.
    static let liveFlags = FSEventStreamCreateFlags(
        kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
    )

    /// The history stream's flags.
    static let historyFlags =
        liveFlags
        // Without this a replay can begin mid-chunk and silently skip the
        // events either side of the boundary.
        | FSEventStreamCreateFlags(kFSEventStreamCreateFlagFullHistory)

    /// The id a stream is given to start from now (read from the header).
    static let sinceNow = UInt64(kFSEventStreamEventIdSinceNow)

    /// About an hour of history: event ids advanced 1,516 a second
    /// system-wide on macOS 26 (measured).
    public static let replayEventLimit: UInt64 = 5_500_000

    /// How often the live stream's newest event is saved as the position of
    /// the shards it kept current.
    public static let positionSaveInterval: TimeInterval = 300

    /// How many replayed paths are worth reading one at a time.
    ///
    /// Above this the replay is answered by naming the subtrees it touched and
    /// letting the sweep redo them, which is the same answer already given when
    /// the file system says it lost track. Reading each path costs an `lstat`,
    /// and a burst of nine hundred of those measured 213 ms — so this bounds
    /// that half of the work to roughly a tenth of a second however long the
    /// application was away.
    public static let replayPathLimit = 500

    /// How long a replay has to go quiet before what it sent is applied. Only
    /// the history-done marker concludes it: its stream stops then.
    public static let replayIdle: TimeInterval = 2

    /// The longest a history stream may stay open. Past it the unread history
    /// is lost, so the root is marked for a rewalk.
    public static let replayCeiling: TimeInterval = 30

    /// The most folders a stream can be told to leave out (read from the
    /// header).
    public static let maxExclusions = 8

    private var stream: FSEventStreamRef?
    /// Stopped from the queue when the replay concludes and from `stop`, so
    /// it is guarded by a lock rather than by either.
    private var historyStream: FSEventStreamRef?
    private let historyLock = NSLock()
    private let queue = DispatchQueue(
        label: "com.kellyredding.galactic.index-watch", qos: .utility
    )
    private let canonicalRoot: String
    /// Canonical folders under the root that the stream does not report.
    let exclusions: [String]
    /// Whether the live stream took `exclusions`; read on the actor that
    /// started it.
    private(set) var exclusionsAccepted = false
    /// Whether the live stream started; read on the actor that started it.
    private(set) var liveStarted = false
    /// The position a replay was started from, or nil when none was.
    private(set) var replayingFrom: UInt64?
    /// Names the walk refuses, read on `queue` only.
    private var skipList: Set<String>
    private let log = FileIndexLog.shared

    /// Set only while a history stream is open. Every access is on `queue`,
    /// which is serial, and that is what makes it safe without a lock.
    private var replaying = false
    private var replayTouched: [String] = []
    private var replayRescan: [String] = []
    /// Read after the live stream started, so anything later is the live
    /// stream's to deliver and untouched shards are current as of it.
    private var replayHorizon: UInt64 = 0
    /// Invalidates a pending idle check when another event arrives, since a
    /// dispatch item cannot be cancelled once scheduled.
    private var replayIdleToken = 0
    /// Invalidates the pending position save when the stream stops or restarts.
    private var positionSaveToken = 0
    /// Keeps a previous replay's ceiling from ending a restarted one.
    private var replayToken = 0

    public init(
        canonicalRoot: String, exclusions: [String] = [],
        skipList: Set<String> = []
    ) {
        self.canonicalRoot = canonicalRoot
        self.exclusions = Array(exclusions.prefix(Self.maxExclusions))
        self.skipList = skipList
    }

    /// Filter later events against a list the walk has since resolved.
    public func update(skipList: Set<String>) {
        queue.async { [self] in self.skipList = skipList }
    }

    func currentSkipList() -> Set<String> {
        queue.sync { skipList }
    }

    deinit {
        stopStream()
        stopHistoryStream()
    }

    // MARK: - Stream position

    public static func currentEventID() -> UInt64 {
        FSEventsGetCurrentEventId()
    }

    /// The volume's UUID, which is what a stored stream position must be keyed
    /// on.
    ///
    /// Never `dev_t`: device numbers are handed out in mount order and are not
    /// stable across reboots, and on an APFS volume group the root, the data
    /// volume and the home directory all report the *same* one. A UUID that
    /// has changed means the event store was thrown away and every position
    /// recorded against it is meaningless.
    public static func volumeUUID(for path: String) -> String? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        guard let uuid = FSEventsCopyUUIDForDevice(info.st_dev) else { return nil }
        guard let string = CFUUIDCreateString(nil, uuid) else { return nil }
        return string as String
    }

    /// How a stream starts, given the oldest position a root's shards hold.
    enum LaunchStart: Equatable {
        case replay(since: UInt64)
        /// Nothing usable to replay from: no position, or one past the current
        /// id, which means the ids wrapped or were reset.
        case fromNow
        /// More history than is worth reading. Start from now and walk instead.
        case fromNowRewalking
    }

    static func launchStart(
        recorded: UInt64?, current: UInt64, limit: UInt64 = replayEventLimit
    ) -> LaunchStart {
        guard let recorded, recorded <= current else { return .fromNow }
        return current - recorded <= limit ? .replay(since: recorded) : .fromNowRewalking
    }

    // MARK: - Lifecycle

    /// Watch from now and, given `since`, replay what changed while nothing was
    /// running. The live stream starts first, so nothing falls between them.
    @discardableResult
    public func start(since: UInt64?) -> Bool {
        stopStream()
        stopHistoryStream()
        replayingFrom = nil

        stream = makeStream(
            since: Self.sinceNow, flags: Self.liveFlags,
            callback: { _, info, count, paths, flags, ids in
                guard let info else { return }
                Unmanaged<FileIndexWatcher>.fromOpaque(info).takeUnretainedValue()
                    .handleLive(count: count, paths: paths, flags: flags, ids: ids)
            }
        )
        if let stream {
            exclusionsAccepted =
                !exclusions.isEmpty
                && FSEventStreamSetExclusionPaths(stream, exclusions as CFArray)
            liveStarted = FSEventStreamStart(stream)
        } else {
            liveStarted = false
        }

        // Zero means "the beginning of time", which is both the value a failed
        // lookup returns and a request to replay the entire event store — tens
        // of seconds of it.
        var history: FSEventStreamRef?
        let horizon = Self.currentEventID()
        let wantsReplay = since.map { $0 != 0 && $0 != Self.sinceNow } ?? false
        // Set before the history stream starts, or its first callbacks find
        // no replay open; cleared too, so a restart takes no earlier buffer.
        queue.sync {
            replayTouched = []
            replayRescan = []
            replayHorizon = horizon
            replaying = wantsReplay
            positionSaveToken += 1
            replayToken += 1
        }
        if let since, wantsReplay {
            history = makeStream(
                since: since, flags: Self.historyFlags,
                callback: { _, info, count, paths, flags, _ in
                    guard let info else { return }
                    Unmanaged<FileIndexWatcher>.fromOpaque(info).takeUnretainedValue()
                        .handleHistory(count: count, paths: paths, flags: flags)
                }
            )
            if let created = history {
                if !exclusions.isEmpty {
                    _ = FSEventStreamSetExclusionPaths(created, exclusions as CFArray)
                }
                if FSEventStreamStart(created) {
                    historyLock.withLock { historyStream = created }
                    replayingFrom = since
                } else {
                    Self.release(created)
                    history = nil
                }
            }
        }
        let replaying = history != nil

        queue.async { [self] in
            if !replaying { self.replaying = false }
            schedulePositionSave(token: positionSaveToken)
            guard replaying else { return }
            scheduleReplayIdle()
            let token = replayToken
            queue.asyncAfter(deadline: .now() + Self.replayCeiling) { [self] in
                guard token == replayToken else { return }
                concludeReplay(reason: "ceiling", complete: false)
            }
        }

        log.record(
            "watch",
            [
                ("event", liveStarted ? "started" : "start-failed"),
                ("root", canonicalRoot),
                ("since", since.map(String.init) ?? "now"),
                ("latency", "\(Self.latency)"),
                (
                    "replaying",
                    since == nil ? "false" : replaying ? "true" : "start-failed"
                ),
                (
                    "excluded",
                    exclusions.isEmpty
                        ? "none" : exclusionsAccepted ? "\(exclusions.count)" : "refused"
                ),
            ]
        )
        return replaying
    }

    public func stop() {
        stopStream()
        stopHistoryStream()
        // A replay's idle and ceiling timers are still queued, and would hand
        // its buffer to whichever root is indexed under this path next.
        queue.async { [self] in
            replaying = false
            positionSaveToken += 1
        }
    }

    private func makeStream(
        since: UInt64, flags: FSEventStreamCreateFlags,
        callback: FSEventStreamCallback
    ) -> FSEventStreamRef? {
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        guard
            let created = FSEventStreamCreate(
                kCFAllocatorDefault, callback, &context,
                [canonicalRoot] as CFArray, FSEventStreamEventId(since),
                Self.latency, flags
            )
        else {
            log.record("watch", [("event", "create-failed"), ("root", canonicalRoot)])
            return nil
        }
        FSEventStreamSetDispatchQueue(created, queue)
        return created
    }

    private func stopStream() {
        guard let stream else { return }
        Self.release(stream)
        self.stream = nil
    }

    private func stopHistoryStream() {
        let history = historyLock.withLock {
            let held = historyStream
            historyStream = nil
            return held
        }
        guard let history else { return }
        Self.release(history)
    }

    private static func release(_ stream: FSEventStreamRef) {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    // MARK: - Events

    private func handleLive(
        count: Int,
        paths: UnsafeMutableRawPointer,
        flags: UnsafePointer<FSEventStreamEventFlags>,
        ids: UnsafePointer<FSEventStreamEventId>
    ) {
        var latest: UInt64 = 0
        for index in 0..<count { latest = max(latest, ids[index]) }
        let sorted = sort(count: count, paths: paths, flags: flags)
        deliver(touched: sorted.touched, rescan: sorted.rescan, through: latest)
    }

    private func handleHistory(
        count: Int,
        paths: UnsafeMutableRawPointer,
        flags: UnsafePointer<FSEventStreamEventFlags>
    ) {
        // Concluded already: the stream is being stopped, and what it still
        // sends is the live stream's to deliver.
        guard replaying else { return }
        let sorted = sort(count: count, paths: paths, flags: flags)
        replayTouched.append(contentsOf: sorted.touched)
        replayRescan.append(contentsOf: sorted.rescan)
        scheduleReplayIdle()
        if sorted.historyDone {
            concludeReplay(reason: "history-done", complete: true)
        } else if replayTouched.count > Self.replayPathLimit {
            // Drained as it fills: past the limit it has earned the cheap
            // answer, and holding the rest risks the ceiling arriving first.
            drainReplay(reason: "batch")
        }
    }

    private func sort(
        count: Int,
        paths: UnsafeMutableRawPointer,
        flags: UnsafePointer<FSEventStreamEventFlags>
    ) -> Triage {
        let list = unsafeBitCast(paths, to: NSArray.self)
        var names: [String] = []
        var bits: [FSEventStreamEventFlags] = []
        names.reserveCapacity(count)
        bits.reserveCapacity(count)
        for index in 0..<count {
            guard let path = list[index] as? String else { continue }
            names.append(path)
            bits.append(flags[index])
        }
        return Self.triage(
            paths: names, flags: bits, canonicalRoot: canonicalRoot,
            exclusions: exclusions, skipList: skipList
        )
    }

    /// One callback's events, sorted before anything reads the disk.
    struct Triage: Equatable {
        var touched: [String] = []
        /// Paths whose subtree must be rewalked. The root itself means every
        /// shard of it.
        var rescan: [String] = []
        var historyDone = false
    }

    /// The flags saying the file system lost track of what happened beneath a
    /// path. Apple's header says the two dropped flags arrive with
    /// must-scan-subdirs, but checking each costs nothing and a dropped flag
    /// arriving alone would otherwise be read as an ordinary change.
    static let lostTrackFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped
    )

    /// Events in `exclusions`, or beneath a `skipList` name by `noteCreated`'s
    /// rule, are dropped here so `classify` never reads them.
    static func triage(
        paths: [String], flags: [FSEventStreamEventFlags],
        canonicalRoot root: String,
        exclusions: [String] = [], skipList: Set<String> = []
    ) -> Triage {
        var result = Triage()
        result.touched.reserveCapacity(paths.count)
        for (path, flag) in zip(paths, flags) {
            // A wrapped counter voids every stored position, and a dropped
            // event may name "/" rather than anything inside the root. Either
            // way the one target sure to contain what was missed is the root.
            if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagEventIdsWrapped) != 0 {
                result.rescan.append(root)
                continue
            }
            if flag & lostTrackFlags != 0 {
                let inside = FilePaths.relative(path, under: root) != nil
                result.rescan.append(inside ? path : root)
                continue
            }
            // Not a path at all: the marker saying the replay is over. It was
            // being skipped as an uninteresting event, which threw away the one
            // signal that says when the flood stops.
            if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 {
                result.historyDone = true
                continue
            }
            if isFiltered(path, root: root, exclusions: exclusions, skipList: skipList) {
                continue
            }
            result.touched.append(path)
        }
        return result
    }

    static func isFiltered(
        _ path: String, root: String, exclusions: [String], skipList: Set<String>
    ) -> Bool {
        for excluded in exclusions
        where path == excluded || path.hasPrefix(excluded + "/") {
            return true
        }
        guard !skipList.isEmpty, let relative = FilePaths.relative(path, under: root)
        else { return false }
        return !FileCorpusStore.isIndexable(relative, skipping: skipList)
    }

    /// Hand a batch to the store, with the newest event id it carried.
    ///
    /// Classified here, on the watcher's own queue, rather than after the hop to
    /// the main actor. This is where the cost is: a burst of nine hundred paths
    /// measured 213 ms in `lstat` alone, because each path is a cold metadata
    /// read somewhere in a tree of nearly a million files. Doing that on the
    /// main actor is what a beach ball is made of, and none of it needs the
    /// store's state — only the answers do.
    ///
    /// Sent even when every path was filtered, so the id reaches the store with
    /// its batch and a saved position never claims an event not yet applied.
    private func deliver(touched: [String], rescan: [String], through latest: UInt64) {
        guard !touched.isEmpty || !rescan.isEmpty || latest > 0 else { return }
        let root = canonicalRoot
        let classified = FileCorpusStore.classify(touched)
        Task {
            await FileCorpusStore.shared.apply(
                created: classified.created, removed: classified.removed,
                rescan: rescan, canonicalRoot: root, deliveredThrough: latest
            )
        }
    }

    private func schedulePositionSave(token: Int) {
        queue.asyncAfter(deadline: .now() + Self.positionSaveInterval) {
            [weak self] in
            guard let self, token == self.positionSaveToken else { return }
            let root = self.canonicalRoot
            Task { await FileCorpusStore.shared.savePositions(canonicalRoot: root) }
            self.schedulePositionSave(token: token)
        }
    }

    /// Answer a whole replay at once.
    ///
    /// One delivery rather than one per callback, and above `replayPathLimit`
    /// the paths are not read at all — the subtrees they fall in are named and
    /// the sweep redoes them. That is not a shortcut: it is the same answer this
    /// watcher already gives when the file system reports it lost track, and for
    /// the same reason. Learning what changed costs a cold `lstat` per path,
    /// which past a certain volume is more expensive than rewalking the few
    /// subtrees involved — and a rewalk is the more accurate answer anyway.
    /// Wait for the replay to go quiet, and apply what it has sent so far.
    private func scheduleReplayIdle() {
        replayIdleToken += 1
        let token = replayIdleToken
        queue.asyncAfter(deadline: .now() + Self.replayIdle) { [self] in
            guard replaying, token == replayIdleToken else { return }
            drainReplay(reason: "idle")
        }
    }

    /// End the replay and stop its stream. Only a replay that reached its
    /// history-done marker is complete; the store treats any other as lost.
    private func concludeReplay(reason: String, complete: Bool) {
        guard replaying else { return }
        replaying = false
        drainReplay(
            reason: reason,
            conclusion: complete ? .complete(horizon: replayHorizon) : .abandoned
        )
        // Not from inside the stream's own callback.
        queue.async { [self] in stopHistoryStream() }
    }

    enum Conclusion {
        case complete(horizon: UInt64)
        case abandoned
    }

    /// Hand over what has accumulated, and empty the buffer.
    private func drainReplay(reason: String, conclusion: Conclusion? = nil) {
        let touched = replayTouched
        let rescan = replayRescan
        replayTouched = []
        replayRescan = []
        guard !touched.isEmpty || !rescan.isEmpty || conclusion != nil else { return }

        let cheap = touched.count > Self.replayPathLimit
        let subtrees =
            cheap
            ? Self.subtrees(of: touched, underCanonical: canonicalRoot) : []
        let concluded: String
        switch conclusion {
        case .complete: concluded = "complete"
        case .abandoned: concluded = "abandoned"
        case nil: concluded = "no"
        }
        log.record(
            "watch",
            [
                ("event", "replay-drained"),
                ("reason", reason),
                ("paths", "\(touched.count)"),
                ("action", cheap ? "rescan-subtrees" : "classify"),
                ("subtrees", "\(subtrees.count)"),
                // A sample, because a count alone cannot say whether these are
                // real shards. Every path should reduce to one of the root's
                // top-level entries, and a reduction producing anything else is
                // marking a shard that does not exist.
                ("sample", subtrees.sorted().prefix(5).joined(separator: ",")),
                ("concluded", concluded),
            ]
        )

        let root = canonicalRoot
        if cheap {
            let all = Array(subtrees) + rescan
            Task {
                await Self.hand(
                    created: [], removed: [], rescan: all, root: root,
                    conclusion: conclusion
                )
            }
            return
        }
        let classified = FileCorpusStore.classify(touched)
        Task {
            await Self.hand(
                created: classified.created, removed: classified.removed,
                rescan: rescan, root: root, conclusion: conclusion
            )
        }
    }

    /// No longer main-actor isolated: this existed to make the hop, and the
    /// store it hands to owns its own isolation now.
    private static func hand(
        created: [FileCorpusStore.Appearance], removed: [String],
        rescan: [String], root: String, conclusion: Conclusion?
    ) async {
        let store = FileCorpusStore.shared
        switch conclusion {
        case nil:
            await store.apply(
                created: created, removed: removed, rescan: rescan,
                canonicalRoot: root
            )
        case .complete(let horizon):
            await store.applyReplay(
                created: created, removed: removed, rescan: rescan,
                canonicalRoot: root, horizon: horizon
            )
        case .abandoned:
            await store.abandonReplay(
                created: created, removed: removed, rescan: rescan,
                canonicalRoot: root
            )
        }
    }

    /// The distinct top-level subtrees a set of paths falls in.
    ///
    /// What `markSubtreeDirty` reduces each path to anyway. Reduced here
    /// instead, off the main actor and before the hop, so twelve thousand paths
    /// become the handful of shards they actually name — one main-actor call
    /// each rather than twelve thousand.
    ///
    /// A path outside the root is dropped rather than guessed at: the stream
    /// watches one root, and anything else arriving is not this index's to
    /// answer for.
    static func subtrees(
        of paths: [String], underCanonical root: String
    ) -> Set<String> {
        var found: Set<String> = []
        for path in paths {
            guard
                let relative = FilePaths.relativeEntry(
                    of: path, underCanonical: root
                )
            else { continue }
            guard let first = relative.split(separator: "/").first else {
                found.insert(root)
                continue
            }
            found.insert(root + "/" + first)
        }
        return found
    }
}
