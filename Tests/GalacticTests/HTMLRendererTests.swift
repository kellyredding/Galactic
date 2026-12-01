import XCTest
@testable import Galactic

final class HTMLRendererTests: XCTestCase {

    // Text that only the reader's own style and script blocks carry.
    private let styleMarker = "Galaxy theme-aware base styles"
    private let scriptMarker = "var leafSel"

    private func offset(of needle: String, in html: String) -> Int? {
        html.range(of: needle).map { html.distance(from: html.startIndex, to: $0.lowerBound) }
    }

    func testAPlainDocumentGetsTheLayerBeforeItsHeadAndBodyClose() {
        let page = "<!doctype html><html><head><title>t</title></head><body><p>hi</p></body></html>"
        let html = HTMLRenderer.document(content: page, isDark: false)

        let style = offset(of: styleMarker, in: html)!
        let script = offset(of: scriptMarker, in: html)!
        XCTAssertLessThan(style, offset(of: "</head>", in: html)!)
        XCTAssertGreaterThan(style, offset(of: "<title>", in: html)!)
        XCTAssertLessThan(script, offset(of: "</body>", in: html)!)
        XCTAssertGreaterThan(script, offset(of: "<p>hi</p>", in: html)!)
    }

    /// DOMPurify, bundled inline, holds this string; the first "</body>" in
    /// the page is inside its script, not the page's own.
    func testAClosingBodyTagInsideAScriptIsNotWhereScriptsGo() {
        let inline = #"<script>var wrap = "<head></head><body>" + x + "</body></html>";</script>"#
        let page = "<!doctype html><html><head></head><body><p>hi</p>\(inline)<script>go()</script></body></html>"
        let html = HTMLRenderer.document(content: page, isDark: false)

        XCTAssertTrue(html.contains(inline), "the page's own script was spliced into")
        let script = offset(of: scriptMarker, in: html)!
        XCTAssertGreaterThan(script, offset(of: "go()", in: html)!)
        let realBodyEnd = html.range(of: "</body>", options: .backwards)!
        XCTAssertLessThan(script, html.distance(from: html.startIndex, to: realBodyEnd.lowerBound))
    }

    func testAClosingHeadTagInsideAHeadScriptIsNotWhereStylesGo() {
        let inline = #"<script>var shell = "<html><head></head><body></body></html>";</script>"#
        let page = "<!doctype html><html><head>\(inline)<title>t</title></head><body><p>hi</p></body></html>"
        let html = HTMLRenderer.document(content: page, isDark: false)

        XCTAssertTrue(html.contains(inline), "the head's script was spliced into")
        let style = offset(of: styleMarker, in: html)!
        XCTAssertGreaterThan(style, offset(of: "<title>", in: html)!)
        XCTAssertLessThan(style, offset(of: "<p>hi</p>", in: html)!)
    }

    func testClosingTagsAreFoundOutsideScriptsOnly() {
        let html = "<head></head><script>'</head></body>'</script><body></body><script>'</body>'</SCRIPT>"
        let head = HTMLRenderer.closingTag("</head>", in: html, last: false)!
        XCTAssertEqual(html.distance(from: html.startIndex, to: head.lowerBound), 6)
        let body = HTMLRenderer.closingTag("</body>", in: html, last: true)!
        XCTAssertEqual(String(html[body.lowerBound...]).prefix(14), "</body><script")
        XCTAssertNil(HTMLRenderer.closingTag("</html>", in: html, last: true))
    }
}
