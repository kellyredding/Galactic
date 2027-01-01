import XCTest
@testable import Galactic

/// Waits for what a test's child process does.
enum ChildWait {

    /// Only ends a wait for something that isn't coming: a busy Mac was
    /// measured taking over 8 s to bring a shell to its first line.
    static let limit: TimeInterval = 60

    /// Seconds a child that should survive sleeps for: one that ended by itself
    /// inside a wait would read as stopped.
    static let childLife = Int(limit) + 30

    static func until(_ met: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(limit)
        while Date() < deadline {
            if met() { return true }
            usleep(10_000)
        }
        return met()
    }

    enum Fate { case answered, ended, silent }

    /// What signals already sent did to `pid`, which answers SIGINFO by writing
    /// to `answers`. The kernel hands over pending signals lowest number first,
    /// so an answer proves it outlived every SIGHUP and SIGTERM before it.
    static func fate(of pid: pid_t, answeringIn answers: URL) -> Fate {
        var fate = Fate.silent
        _ = until {
            if (try? Data(contentsOf: answers))?.isEmpty == false {
                fate = .answered
            } else if ClaudeSessionGuard.processStart(pid) == nil {
                fate = .ended
            } else {
                // Ignored until the child has its handler, so asked again.
                kill(pid, SIGINFO)
            }
            return fate != .silent
        }
        return fate
    }
}

extension XCTestCase {

    /// A path for a child to write to. Removed at teardown, not by the caller's
    /// `defer`: XCTest reports a `try?` that fails there in place of the error
    /// being thrown.
    func childFile() -> URL {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("galactic-child-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }
}
