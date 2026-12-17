import Combine
import XCTest

/// Waiting for a presenter to reach a state, keyed on the state itself.
///
/// The condition is re-checked each time the presenter publishes, so how long
/// it takes is the machine's business. The timeout only ends a hang.
@MainActor
extension XCTestCase {

    /// A hang guard, not a deadline: a healthy run never comes near it.
    static var presenterHangGuard: TimeInterval { 60 }

    private func watching<Object: ObservableObject>(
        _ description: String,
        on object: Object,
        until condition: @escaping @MainActor () -> Bool
    ) -> (met: XCTestExpectation, subscription: AnyCancellable) {
        let met = expectation(description: description)
        met.assertForOverFulfill = false
        let check: @MainActor () -> Void = {
            if condition() { met.fulfill() }
        }
        // `objectWillChange` fires before the new value is stored, so look
        // again once the publishing call has returned.
        let subscription = object.objectWillChange.sink { _ in
            Task { @MainActor in check() }
        }
        check()
        return (met, subscription)
    }

    /// For a synchronous test: spins the main loop until `condition` holds.
    func settle<Object: ObservableObject>(
        _ description: String,
        on object: Object,
        file: StaticString = #filePath,
        line: UInt = #line,
        until condition: @escaping @MainActor () -> Bool
    ) {
        let (met, subscription) = watching(description, on: object, until: condition)
        let result = XCTWaiter().wait(
            for: [met], timeout: Self.presenterHangGuard
        )
        subscription.cancel()
        if result != .completed {
            XCTFail("the test hung waiting for \(description)", file: file, line: line)
        }
    }

    /// For an async test: suspends, leaving the main actor free to publish.
    func settleAsync<Object: ObservableObject>(
        _ description: String,
        on object: Object,
        file: StaticString = #filePath,
        line: UInt = #line,
        until condition: @escaping @MainActor () -> Bool
    ) async {
        let (met, subscription) = watching(description, on: object, until: condition)
        let result = await XCTWaiter().fulfillment(
            of: [met], timeout: Self.presenterHangGuard
        )
        subscription.cancel()
        if result != .completed {
            XCTFail("the test hung waiting for \(description)", file: file, line: line)
        }
    }
}
