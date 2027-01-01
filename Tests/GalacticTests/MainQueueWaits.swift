import Foundation

/// Returns once the main queue has run what is queued on it now.
@MainActor
func drainMainQueue() async {
    await withCheckedContinuation { next in
        DispatchQueue.main.async { next.resume() }
    }
}

/// Returns once a main-queue timer of `delay`, set now, has run. Timers run in
/// the order they fall due, so one set earlier and no longer has run too.
@MainActor
func passMainQueueTimer(_ delay: TimeInterval) async {
    await withCheckedContinuation { next in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { next.resume() }
    }
}
