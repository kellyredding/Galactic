import AppKit
import Foundation
import XCTest
@testable import Galactic

/// Which addresses may be opened, and how the attributed emitter draws a link
/// to one that may and one that may not.
///
/// The first table asks the function. The rest render markdown, so the
/// addresses reach it the way the parse gives them.
final class OpenableAddressTests: XCTestCase {

    // MARK: - The function

    func testAnswersEachAddress() {
        let live: [(String, String)] = [
            ("http://example.com/a", "http://example.com/a"),
            ("HTTPS://example.com/A", "https://example.com/A"),
            ("https://example.com:8443/a?b=1#c", "https://example.com:8443/a?b=1#c"),
            ("https://example.com/?a=1&b=2", "https://example.com/?a=1&b=2"),
            ("https://example.com/a_b", "https://example.com/a_b"),
            ("https://example.com/a%20b", "https://example.com/a%20b"),
            ("https://user@example.com/a", "https://user@example.com/a"),
            ("https://other.example", "https://other.example"),
            ("mailto:a@example.com", "mailto:a@example.com"),
            ("MailTo:a@example.com", "mailto:a@example.com"),
            ("mailto:a@example.com?subject=s&body=b&cc=c@example.com",
             "mailto:a@example.com?subject=s&body=b&cc=c@example.com"),
            ("mailto:a@example.com?x-field=1", "mailto:a@example.com?x-field=1"),
            ("mailto:a%2Btag@example.com", "mailto:a%2Btag@example.com"),
            ("mailto:a@b.example,c@d.example", "mailto:a@b.example,c@d.example"),
            ("http://[::1]:8080/p", "http://[::1]:8080/p"),
            ("https://münchen.example/", "https://xn--mnchen-3ya.example/"),
        ]
        for (address, url) in live {
            XCTAssertEqual(
                OpenableAddress.url(address)?.absoluteString, url, address
            )
        }

        let refused = [
            "https:foo",
            "https:///example.com/a",
            "https://:80/a",
            "https://user@/a",
            "mailto:",
            "mailto:?subject=s",
            "mailto:?cc=a@example.com",
            "mailto:@example.com",
            "mailto:someone@",
            "mailto:a%40example.com",
            "tel:+1-555-555-0100",
            "javascript:alert(1)",
            "JaVaScRiPt:alert(1)",
            "%68ttps://example.com/a",
            "file:///nowhere/at/all.txt",
            "otherapp://open",
            "intent://example.com#Intent;end",
            "data:text/html,hello",
            "ssh://host.example",
            #"https:\\a.example"#,
            "example.com/a",
            "../a/b.md",
            "#part",
            "//example.com/a",
            "",
        ]
        for address in refused {
            XCTAssertNil(OpenableAddress.url(address), address)
        }
    }

    func testAControlCharacterAnywhereIsRefused() {
        for address in [
            "\u{1}https://example.com",
            "ht\ttps://example.com",
            "https://exam\nple.com",
            "https://example.com/a\u{7F}",
            "https://example.com/a\u{85}",
            "mailto:a@example.com\r",
        ] {
            XCTAssertNil(OpenableAddress.url(address), address.debugDescription)
        }
    }

    /// Taking off `<` `>` and trimming are the parse's work, done before an
    /// address arrives here.
    func testTakesTheAddressAsGiven() {
        for address in [
            " https://example.com",
            "https://example.com ",
            "<https://example.com>",
        ] {
            XCTAssertNil(OpenableAddress.url(address), address)
        }
    }

    // MARK: - Drawing

    /// What parsing and drawing add to the function's answers.
    func testDrawsEachLink() {
        let file = "file:///nowhere/at/all.txt"
        assertRenders([
            Case("a live link's scheme is put in lowercase", "[x](HTTPS://example.com/A)",
                 "x", [Link("x", "https://example.com/A")]),
            Case("an entity in a web address is decoded",
                 "[x](https://example.com/?a=1&amp;b=2)",
                 "x", [Link("x", "https://example.com/?a=1&b=2")]),
            Case("a backslash escape in a web address is decoded",
                 "[x](https://example.com/a\\_b)",
                 "x", [Link("x", "https://example.com/a_b")]),
            Case("a scheme spelt with an entity is judged by what it decodes to, live",
                 "[x](&#104;ttps://example.com/a)",
                 "x", [Link("x", "https://example.com/a")]),
            Case("a destination in angle brackets", "[x](<https://example.com/a>)",
                 "x", [Link("x", "https://example.com/a")]),
            Case("a user name before a host is live",
                 "[x](https://user@example.com/a)",
                 "x", [Link("x", "https://user@example.com/a")]),
            Case("a live link whose label is another address keeps its label",
                 "[https://shown.example](https://real.example)",
                 "https://shown.example",
                 [Link("https://shown.example", "https://real.example")]),
            Case("a web address in angle brackets, in capitals",
                 "<HTTPS://example.com/a>",
                 "HTTPS://example.com/a",
                 [Link("HTTPS://example.com/a", "https://example.com/a")]),
            Case("an email address in angle brackets is live", "Ask <a@example.com> now",
                 "Ask a@example.com now",
                 [Link("a@example.com", "mailto:a@example.com")]),

            Case("a scheme spelt with an entity is judged by what it decodes to, refused",
                 "[x](&#106;avascript:alert(1))", "x (javascript:alert(1))"),
            Case("another app's address is refused", "[x](otherapp://open)",
                 "x (otherapp://open)"),
            Case("a reference link to a file is refused", "[x][r]\n\n[r]: file:///a",
                 "x (file:///a)"),
            Case("another app's address in angle brackets keeps them",
                 "join <ssh://host.example> now", "join <ssh://host.example> now"),
            Case("a label that is the address in angle brackets",
                 "[<ssh://host.example>](ssh://host.example)",
                 "<ssh://host.example>"),
            Case("a label that is a web address in angle brackets",
                 "[<https://example.com>](ssh://host.example)",
                 "https://example.com (ssh://host.example)"),
            Case("a refused link with a styled web address as its label",
                 "[**https://a.example**](ssh://b.example)",
                 "https://a.example (ssh://b.example)"),
            Case("no address, a label in angle brackets", "[<https://shown.example>]()",
                 "[<https://shown.example>]()"),
            Case("no address, angle brackets inside the label",
                 "[a <https://shown.example> b]()",
                 "[a <https://shown.example> b]()"),
            Case("a refused link's title isn't drawn", "[x](\(file) \"title\")",
                 "x (\(file))"),
            Case("a refused link in a list, beside a live one",
                 "- [x](\(file))\n- [y](https://example.com/a)",
                 "•\tx (\(file))\n•\ty", [Link("y", "https://example.com/a")]),
            Case("a refused address keeps its capitals", "[x](OtherApp://Open)",
                 "x (OtherApp://Open)"),
            Case("a refused address is drawn without decoding it",
                 "[x](mailto:a%40example.com)", "x (mailto:a%40example.com)"),

            Case("a live link with no label shows its address",
                 "go [](https://example.com/bare) now",
                 "go https://example.com/bare now",
                 [Link("https://example.com/bare", "https://example.com/bare")]),

            Case("a picture at a web address is its description, linked to it",
                 "![alt](https://example.com/a.png)", "alt",
                 [Link("alt", "https://example.com/a.png")]),
            Case("a live link around an image is the alt text, linked",
                 "[![alt](a.png)](https://example.com/a)",
                 "alt", [Link("alt", "https://example.com/a")]),
            Case("a refused link around an image", "[![alt](a.png)](\(file))",
                 "alt (\(file))"),
            Case("a refused link around an image with no alt text",
                 "[![](a.png)](\(file))", "a.png (\(file))"),
            Case("a web address in a picture's alt text is linked",
                 "![see https://example.com](file:///a.png)",
                 "see https://example.com (file:///a.png)",
                 [Link("https://example.com", "https://example.com")]),
            Case("a picture with no alt text is its web address",
                 "before ![](https://a.example/a.png) after",
                 "before https://a.example/a.png after",
                 [Link("https://a.example/a.png", "https://a.example/a.png")]),
            Case("such an address is linked whole",
                 "![](<https://a.example/a b.png>)",
                 "https://a.example/a b.png",
                 [Link("https://a.example/a b.png", "https://a.example/a%20b.png")]),
            Case("a live link around it keeps its own destination",
                 "[![](https://a.example/a.png)](https://example.com/a)",
                 "https://a.example/a.png",
                 [Link("https://a.example/a.png", "https://example.com/a")]),
            Case("a refused link around it",
                 "[![](https://a.example/a.png)](ssh://b.example)",
                 "https://a.example/a.png (ssh://b.example)"),
            Case("a picture with no description is its address, plain",
                 "before ![](a.png) after", "before a.png after"),
            Case("an address that can't be opened follows the description",
                 "![graph](plot.png)", "graph (plot.png)"),
            Case("a pasted picture shows its kind",
                 "![](data:image/gif;base64,R0lG)", "data:image/gif…"),
            Case("a pasted picture's scheme in capitals",
                 "![](DATA:image/gif,R0lG)", "DATA:image/gif…"),
            Case("a described pasted picture is its description alone",
                 "![graph](data:image/gif;base64,R0lG)", "graph"),
            Case("a live link around a described picture takes its words",
                 "[![graph](https://a.example/g.png)](https://example.com/g)",
                 "graph", [Link("graph", "https://example.com/g")]),
            Case("a refused link around a described picture",
                 "[![graph](https://a.example/g.png)](ssh://b.example)",
                 "graph (ssh://b.example)"),
            Case("a refused link around a pasted picture",
                 "[![](data:image/gif;base64,R0lG)](ssh://b.example)",
                 "data:image/gif… (ssh://b.example)"),
        ])
    }

    /// The parse takes off `<` `>`, then trims, then decodes.
    func testAnAddressIsTrimmedBeforeItIsDecoded() {
        assertRenders([
            Case("spaces inside the angle brackets", "[x](< https://example.com/a >)",
                 "x", [Link("x", "https://example.com/a")]),
            Case("a space spelt with an entity", "[x](&#32;https://example.com/a)",
                 "x ( https://example.com/a)"),
        ])
    }

    // MARK: - A link with no address

    func testALinkWithNoAddressShowsAsTyped() {
        assertRenders([
            Case("in a sentence", "read [atlas]() today", "read [atlas]() today"),
            Case("a call", "queue[job]() runs", "queue[job]() runs"),
            Case("empty angle brackets",
                 "see [atlas](<>) here", "see [atlas](<>) here"),
            Case("spaces", "see [atlas](   ) here", "see [atlas](   ) here"),
            Case("a title that looks like an end",
                 "a [atlas](<> 'n](m') b", "a [atlas](<> 'n](m') b"),
            Case("a reference by a second name",
                 "a [atlas][m] b\n\n[m]: <>", "a [atlas][m] b"),
            Case("a reference with empty brackets",
                 "a [atlas][] b\n\n[atlas]: <>", "a [atlas][] b"),
            Case("a reference by its name alone",
                 "a [atlas] b\n\n[atlas]: <>", "a [atlas] b"),
            Case("no label", "[]()", "[]()"),
            Case("an end inside code in the label",
                 "see [`a]()`]() now", "see [a]()]() now"),
            Case("brackets in the label", "[a [b] c]()", "[a [b] c]()"),
            Case("a web address as the label stays dead",
                 "see [https://atlas.example]() now",
                 "see [https://atlas.example]() now"),
            Case("in a cell", "| x |\n|---|\n| run[n](<>) |", "x\nrun[n](<>)"),
            Case("in a sentence a table follows",
                 "go[k]() first\n| x |\n|---|\n| 1 |", "go[k]() first\nx\n1"),
            Case("on an indented later line",
                 "one\n   two[k]( ) end", "one two[k]( ) end"),
            Case("on a later line short of its item's indent",
                 "- one\ntwo[k](<>) end", "•\tone two[k](<>) end"),
            Case("on a later line of a quote",
                 "> one\n>    two[k]( ) end", "one two[k]( ) end"),
            Case("on a later line that starts with a tab",
                 "one\n\ttwo[k]( ) end", "one two[k]( ) end"),
            Case("a title in double quotes",
                 "see [atlas](<> \"old map\") here",
                 "see [atlas](<> \"old map\") here"),
            Case("after a line broken by a backslash",
                 "Calls\\\nsize[queue]\ndrop[row]() first",
                 "Calls\nsize[queue] drop[row]() first"),
            Case("a reference after a stray bracket",
                 "oops][b] x\n\n[b]: <>", "oops][b] x"),
            Case("a reference right under its definition",
                 "[i]: <>\nuse x[i] now", "use x[i] now"),
            Case("a live link beside them stays live",
                 "[live](https://example.com/a), [shut](ssh://b.example), [not]()",
                 "live, shut (ssh://b.example), [not]()",
                 [Link("live", "https://example.com/a")]),
            Case("a picture with no address is its description",
                 "a ![atlas]() b", "a atlas b"),
        ])
    }

    func testALongLineOfLinksWithNoAddressIsDrawnPromptly() {
        let line = String(repeating: "[a]() ", count: 16_000) + "end"
        let start = Date()
        let drawn = MarkdownAttributedText.attributed(line).string
        XCTAssertLessThan(Date().timeIntervalSince(start), 30)
        XCTAssertTrue(drawn == line)
    }

    func testALinkWithNoAddressKeepsItsLabelsStyling() {
        let body = NSFont.systemFont(ofSize: 13)
        let rendered = MarkdownAttributedText.attributed(
            "[**atlas**]()", bodyFont: body
        )
        XCTAssertEqual(rendered.string, "[atlas]()")
        var bold: [Bool] = []
        rendered.enumerateAttribute(
            .font, in: NSRange(location: 0, length: rendered.length)
        ) { value, range, _ in
            let traits = (value as? NSFont)?.fontDescriptor.symbolicTraits
            bold += Array(
                repeating: traits?.contains(.bold) == true, count: range.length
            )
        }
        XCTAssertEqual(bold, [false] + Array(repeating: true, count: 5)
            + [false, false, false])
    }

    // MARK: - Inside a picture's name, and labels that can't be seen

    func testALinkInAPicturesNameIsWrittenOut() {
        let picture = "https://example.com/p.png"
        let written = "at map (https://a.example/m) end"
        assertRenders([
            Case("under the picture's link",
                 "![at [map](https://a.example/m) end](\(picture))", written,
                 [Link(written, picture)]),
            Case("inside bold",
                 "![**[map](https://a.example/m)**](\(picture))",
                 "map (https://a.example/m)",
                 [Link("map (https://a.example/m)", picture)]),
            Case("an address in angle brackets keeps them",
                 "![<https://a.example/m>](\(picture))",
                 "<https://a.example/m>",
                 [Link("<https://a.example/m>", picture)]),
        ])
    }

    func testALiveLinkWhoseLabelCantBeSeenShowsItsAddress() {
        let address = "https://example.com/z"
        assertRenders([
            Case("zero-width spaces", "[\u{200B}\u{2060}](\(address))", address,
                 [Link(address, address)]),
            Case("a space", "[ ](\(address))", address, [Link(address, address)]),
            Case("one that can be seen keeps its label",
                 "[\u{200B}z](\(address))", "\u{200B}z",
                 [Link("\u{200B}z", address)]),
        ])
    }

    // MARK: - A refused link

    func testAStyledLabelKeepsItsStylingAndTheAddressIsInTheBodyFont() throws {
        let body = NSFont.systemFont(ofSize: 13)
        let rendered = MarkdownAttributedText.attributed(
            "[**bold** and `code`](ssh://host.example)", bodyFont: body
        )
        let ns = rendered.string as NSString
        func font(at words: String) throws -> NSFont {
            try XCTUnwrap(rendered.attribute(
                .font, at: ns.range(of: words).location, effectiveRange: nil
            ) as? NSFont)
        }

        XCTAssertTrue(try font(at: "bold").fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertEqual(
            try font(at: "code"),
            NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        )
        var run = NSRange()
        let address = ns.range(of: " (ssh://host.example)")
        let drawn = rendered.attribute(
            .font, at: address.location,
            longestEffectiveRange: &run, in: address
        ) as? NSFont
        XCTAssertEqual(drawn, body)
        XCTAssertEqual(run, address)
    }

    func testARefusedAddressIsDrawnAsItIs() {
        assertRenders([
            Case("a line break", "[x](java&#10;script:alert(1))",
                 "x (java\nscript:alert(1))"),
        ])
    }

    // MARK: - Bare addresses

    func testABareAddressFollowsTheSameRule() {
        assertRenders([
            Case("with a host", "see http://example.com/a",
                 "see http://example.com/a",
                 [Link("http://example.com/a", "http://example.com/a")]),
            Case("no host", "see https:///example.com/a",
                 "see https:///example.com/a"),
            Case("only a port", "see https://:80/a", "see https://:80/a"),
            Case("only a user name", "see https://user@/a", "see https://user@/a"),
            Case("a control character", "see https://example.com/a\u{1}b",
                 "see https://example.com/a\u{1}b"),
        ])
    }

    // MARK: - Helpers

    private struct Link: Equatable {
        let text: String
        let url: String

        init(_ text: String, _ url: String) {
            self.text = text
            self.url = url
        }
    }

    private struct Case {
        let name: String
        let source: String
        let text: String
        let links: [Link]

        init(
            _ name: String, _ source: String, _ text: String,
            _ links: [Link] = []
        ) {
            self.name = name
            self.source = source
            self.text = text
            self.links = links
        }
    }

    private func assertRenders(
        _ cases: [Case], file: StaticString = #filePath, line: UInt = #line
    ) {
        for one in cases {
            let rendered = MarkdownAttributedText.attributed(one.source)
            var links: [Link] = []
            rendered.enumerateAttribute(
                .link,
                in: NSRange(location: 0, length: rendered.length)
            ) { value, range, _ in
                guard let value else { return }
                links.append(Link(
                    rendered.attributedSubstring(from: range).string,
                    (value as? URL)?.absoluteString ?? "\(value)"
                ))
            }
            XCTAssertEqual(rendered.string, one.text, one.name, file: file, line: line)
            XCTAssertEqual(links, one.links, one.name, file: file, line: line)
        }
    }
}
