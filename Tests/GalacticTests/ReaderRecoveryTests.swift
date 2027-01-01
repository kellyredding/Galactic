import AppKit
import SwiftUI
import WebKit
import XCTest

@testable import Galactic

/// A reader page that WebKit would throw away: a Reload from the page's own
/// context menu, or its web content process ending.
///
/// SwiftUI builds no view in a test process, so these drive the reader's own
/// parts — its load address, its coordinator, its redraw — against real WebKit.
@MainActor
final class ReaderRecoveryTests: XCTestCase {

    private var initRescues: [String?] = []

    private func reader(baseURL: URL?) -> ReaderHostView {
        ReaderHostView(
            isDark: false,
            reloadToken: "page",
            document: { "<html><body><p>reader page</p></body></html>" },
            annotationInitJS: { [unowned self] rescued in
                initRescues.append(rescued)
                return "window.initRuns = (window.initRuns || 0) + 1"
            },
            baseURL: baseURL,
            webView: .constant(nil),
            isVisibleSurface: true
        )
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func eval(_ view: WKWebView, _ js: String) async -> String {
        let result = try? await view.evaluateJavaScript(js)
        return result.map { "\($0)" } ?? ""
    }

    private func text(_ view: WKWebView) async -> String {
        await eval(view, "document.body ? document.body.innerText : ''")
    }

    /// Waits for `js` to answer `expected`.
    private func waitFor(
        _ view: WKWebView, _ js: String, toContain expected: String
    ) async -> Bool {
        let end = Date().addingTimeInterval(ChildWait.limit)
        while Date() < end {
            if await eval(view, js).contains(expected) { return true }
            settle(0.05)
        }
        return false
    }

    /// Waits for `view` to have no load under way.
    private func rest(_ view: WKWebView) {
        let end = Date().addingTimeInterval(ChildWait.limit)
        while view.isLoading, Date() < end { settle(0.01) }
        XCTAssertFalse(view.isLoading, "the load never ended")
    }

    /// A page loaded as a reader loads one: its coordinator is the navigation
    /// delegate before the first load.
    private func loaded(
        _ html: String, baseURL: URL?, coordinator: ReaderHostView.Coordinator
    ) async -> WKWebView {
        let view = ReaderWebView(
            frame: NSRect(x: 0, y: 0, width: 400, height: 300),
            configuration: WKWebViewConfiguration()
        )
        view.navigationDelegate = coordinator
        view.loadHTMLString(html, baseURL: baseURL)
        let drawn = await waitFor(view, "document.body ? document.body.innerText : ''", toContain: "page")
        XCTAssertTrue(drawn, "the page never drew")
        return view
    }

    // MARK: - Reload

    /// Reloads, and waits for the reload to end, whatever came of it.
    private func reload(_ view: WKWebView) {
        rest(view)
        XCTAssertNotNil(view.reload())
        XCTAssertTrue(view.isLoading, "the reload never started")
        rest(view)
    }

    func testWebKitBlanksAPageWithNoBaseOnReload() async {
        let coordinator = reader(baseURL: nil).makeCoordinator()
        let view = await loaded("<p>bare page</p>", baseURL: nil, coordinator: coordinator)

        reload(view)

        let text = await text(view)
        XCTAssertFalse(text.contains("bare page"), "the premise moved: WebKit kept the page")
    }

    func testAReaderWithNoBaseLoadsUnderTheFallback() {
        XCTAssertEqual(reader(baseURL: nil).loadBase, ReaderHostView.fallbackBaseURL)
    }

    func testAHostsOwnBaseIsLeftAlone() {
        let own = URL(string: "galaxy://artifact-reader")!
        XCTAssertEqual(reader(baseURL: own).loadBase, own)
    }

    func testReloadLeavesAPageUnderTheFallbackWhereItWas() async {
        let coordinator = reader(baseURL: nil).makeCoordinator()
        let view = await loaded(
            "<p>reader page</p>", baseURL: ReaderHostView.fallbackBaseURL, coordinator: coordinator
        )

        reload(view)

        let text = await text(view)
        XCTAssertTrue(text.contains("reader page"), "Reload blanked the reader")
    }

    // MARK: - Configuring the web view

    private final class NoopSchemeHandler: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {}
        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
    }

    func testAHostConfiguresTheConfigurationTheWebViewIsMadeFrom() {
        let handler = NoopSchemeHandler()
        var host = reader(baseURL: nil)
        host.configure = { $0.setURLSchemeHandler(handler, forURLScheme: "pages") }

        let config = host.makeConfiguration(host.makeCoordinator())

        XCTAssertTrue(
            config.urlSchemeHandler(forURLScheme: "pages") as AnyObject === handler
        )
    }

    // MARK: - The page's process ending

    func testAReaderDrawsItsPageAgainWhenItsProcessEnds() async {
        let host = reader(baseURL: nil)
        let coordinator = host.makeCoordinator()
        coordinator.redraw = host.redraw(coordinator)
        let view = await loaded("<p>stale page</p>", baseURL: nil, coordinator: coordinator)

        coordinator.webViewWebContentProcessDidTerminate(view)

        let redrawn = await waitFor(
            view, "document.body ? document.body.innerText : ''", toContain: "reader page"
        )
        XCTAssertTrue(redrawn, "the reader stayed blank")
        let ranOnce = await waitFor(view, "String(window.initRuns)", toContain: "1")
        XCTAssertTrue(ranOnce, "the new page's init script didn't run")
        XCTAssertEqual(view.url, ReaderHostView.fallbackBaseURL)
        XCTAssertEqual(initRescues.count, 1)
        XCTAssertNil(initRescues.first ?? "rescued", "a page that's gone has nothing to rescue")
    }

    func testAnEndedProcessWithNothingToDrawIsLeftAlone() async {
        let coordinator = reader(baseURL: nil).makeCoordinator()
        let view = await loaded("<p>stale page</p>", baseURL: nil, coordinator: coordinator)

        rest(view)
        coordinator.webViewWebContentProcessDidTerminate(view)
        // `isLoading` is true as soon as a load is asked for; the turn catches
        // one put off to the main queue.
        await withCheckedContinuation { next in
            DispatchQueue.main.async { next.resume() }
        }
        XCTAssertFalse(view.isLoading, "something was loaded into the view")

        let text = await text(view)
        XCTAssertTrue(text.contains("stale page"))
    }
}
