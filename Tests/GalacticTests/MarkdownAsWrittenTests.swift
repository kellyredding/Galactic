import AppKit
import Foundation
import XCTest
@testable import Galactic

final class MarkdownAsWrittenTests: XCTestCase {

    // MARK: - Punctuation

    func testDashesDotsAndQuotesStayAsTyped() {
        let compare = "https://example.com/compare/v1...v2"
        assertRenders([
            Case("a long option keeps both hyphens",
                 "sort it --reverse today", "sort it --reverse today"),
            Case("three hyphens", "wait --- then go", "wait --- then go"),
            Case("straight quotes and three dots",
                 "she said \"quoted\", 'single', it's...",
                 "she said \"quoted\", 'single', it's..."),
            Case("dots in a bare address stay, and in its link",
                 "see \(compare)", "see \(compare)", [Link(compare, compare)]),
            Case("a link's label keeps its hyphens",
                 "[a -- b](\(compare))", "a -- b", [Link("a -- b", compare)]),
            Case("code is as it was",
                 "`a --b` and `\"c\"...`\n\n```\nd --e...\n```",
                 "a --b and \"c\"...\nd --e..."),
        ])
    }

    // MARK: - HTML

    func testHTMLShowsAsItWasWritten() {
        let memo = "<memo>\nLunch is at noon.\n</memo>"
        let pre = "<pre>\n  a -- \"b\"\n\n  c\n</pre>"
        assertRenders([
            Case("a type parameter reads as a tag",
                 "Return a Set<Int> instead", "Return a Set<Int> instead"),
            Case("a comment in a sentence",
                 "call <!-- soon --> Ann", "call <!-- soon --> Ann"),
            Case("a pair of tags",
                 "<b>loud</b> words", "<b>loud</b> words"),
            Case("a block between paragraphs",
                 "Before\n\n\(memo)\n\nAfter", "Before\n\(memo)\nAfter"),
            Case("a comment at the head of a line",
                 "Intro\n\n<!-- later on --> water ferns",
                 "Intro\n<!-- later on --> water ferns"),
            Case("a block keeps its indents and blank lines",
                 "\(pre)\n\nAfter", "\(pre)\nAfter"),
            Case("a block in a list item",
                 "- item\n\n  <!-- note -->", "•\titem\n<!-- note -->"),
            Case("a block in a quote loses only the quote's mark",
                 "> <memo>\n> Lunch is at noon.\n> </memo>", memo),
            Case("HTML in a link's label",
                 "[<kbd>Esc</kbd> key](https://example.com/a)",
                 "<kbd>Esc</kbd> key",
                 [Link("<kbd>Esc</kbd> key", "https://example.com/a")]),
            Case("HTML in a refused link's label",
                 "[<b>x</b>](ssh://host.example)",
                 "<b>x</b> (ssh://host.example)"),
            Case("Markdown inside a block shows as typed",
                 "Before\n\n<div>\nShip **Friday**, `now` &amp; \"here\"\n</div>",
                 "Before\n<div>\nShip **Friday**, `now` &amp; \"here\"\n</div>"),
            Case("a line that starts with a comment, marks and all",
                 "Before\n\n<!-- later --> book **the room**",
                 "Before\n<!-- later --> book **the room**"),
            Case("Markdown set apart from its tags is formatted",
                 "<plan>\n\nPaint the **fence**.\n\n</plan>",
                 "<plan>\nPaint the fence.\n</plan>"),
            Case("a paragraph that starts with a tag, between two others",
                 "Before\n\n<br> ring Bo\n\nAfter",
                 "Before\n<br> ring Bo\nAfter"),
        ])
    }

    func testABareAddressInHTMLIsLive() {
        let address = "https://example.com/a"
        let tag = "<a href=\"\(address)\">our notes</a>"
        let block = "<context>\nSee \(address) today\n</context>"
        assertRenders([
            Case("in a tag, and not the tag's words",
                 "Skim \(tag) first", "Skim \(tag) first",
                 [Link(address, address)]),
            Case("in a block", block, block, [Link(address, address)]),
            Case("in a comment in a sentence",
                 "a <!-- \(address) --> b", "a <!-- \(address) --> b",
                 [Link(address, address)]),
            Case("in a tag in a cell",
                 "| a |\n|---|\n| \(tag) |", "a\n\(tag)",
                 [Link(address, address)]),
            Case("in a tag in a link's label, the link wins",
                 "[<i title=\"\(address)\">x](https://example.com/b)",
                 "<i title=\"\(address)\">x",
                 [Link("<i title=\"\(address)\">x", "https://example.com/b")]),
        ])
    }

    func testAnAddressInHTMLStopsAtADoubleQuote() {
        let file = "https://example.com/p.png"
        let picture = "<img src=\"\(file)\"/>"
        let address = "https://example.com/a"
        let script = "<script>\n{\"url\":\"\(address)\",\"n\":1}\n</script>"
        assertRenders([
            Case("in a self-closed tag", picture, picture, [Link(file, file)]),
            Case("in JSON in a script", script, script, [Link(address, address)]),
        ])
    }

    func testAnAmpersandEntityInHTMLIsDecodedInTheLinkAlone() {
        let typed = "https://example.com/s?x=1&amp;y=2"
        let opened = "https://example.com/s?x=1&y=2"
        let tag = "see <a href=\"\(typed)\">here</a>"
        let block = "<p>\n\(typed)\n</p>"
        assertRenders([
            Case("in a tag", tag, tag, [Link(typed, opened)]),
            Case("in a block", block, block, [Link(typed, opened)]),
            Case("outside HTML it is decoded once, by the parse",
                 "at https://example.com/s?x=1&amp;amp;y=2", "at \(typed)",
                 [Link(typed, typed)]),
        ])
    }

    func testATagOrCommentNeverClosedHidesNothing() {
        let comment = "<!-- draft\n\nWater the **plants**."
        let script = "<script>\nhi\n\nthen wait."
        assertRenders([
            Case("a comment that starts a line",
                 "Before\n\n\(comment)", "Before\n\(comment)"),
            Case("a comment inside a sentence",
                 "Ring the bell <!-- twice\n\nThen wait.",
                 "Ring the bell <!-- twice\nThen wait."),
            Case("a tag on its own line",
                 "<context>\nnotes\n\nThen **rest**.",
                 "<context>\nnotes\nThen rest."),
            Case("a script", "Before\n\n\(script)", "Before\n\(script)"),
        ])
    }

    // MARK: - Angle brackets

    func testAnAngleAddressThatIsNotLiveKeepsItsBrackets() {
        let address = "ssh://host.example"
        assertRenders([
            Case("a type with colons",
                 "a queue<net::socket> of them", "a queue<net::socket> of them"),
            Case("in a heading, inside bold",
                 "## **<\(address)>**", "<\(address)>"),
            Case("on a wrapped line that was indented",
                 "é one\n   two <\(address)>", "é one two <\(address)>"),
            Case("in a cell, after a pipe",
                 "| a |\n|---|\n| x \\| <\(address)> |", "a\nx | <\(address)>"),
            Case("in a quote", "> one\n> <\(address)>", "one <\(address)>"),
            Case("an email address that can't be opened",
                 "<a?b@example.com>", "<a?b@example.com>"),
            Case("written as a link, there are no brackets to keep",
                 "[\(address)](\(address))", address),
            Case("an address in angle brackets as a destination",
                 "[x](<\(address)>)", "x (\(address))"),
            Case("a reference by its name alone",
                 "[home]\n\n[home]: \(address)", "home (\(address))"),
            Case("a live one drops them",
                 "<https://example.com/a>", "https://example.com/a",
                 [Link("https://example.com/a", "https://example.com/a")]),
            Case("in a sentence a table follows",
                 "one <std::string> apiece\n| a |\n|---|\n| 1 |",
                 "one <std::string> apiece\na\n1"),
        ])
    }

    func testABodyThatIsOnlyHTMLShowsItsSourceOnce() {
        assertRenders([
            Case("one tag, with the line break after it", "<br>\n", "<br>"),
            Case("two tags on one line", "<a-b></a-b>", "<a-b></a-b>"),
            Case("two blocks",
                 "<!-- a -->\n\n<!-- b -->", "<!-- a -->\n<!-- b -->"),
        ])
    }

    func testHTMLIsInTheBodyFont() {
        let body = NSFont.systemFont(ofSize: 13)
        let rendered = MarkdownAttributedText.attributed(
            "a <i> b\n\n<hr>", bodyFont: body
        )
        XCTAssertEqual(rendered.string, "a <i> b\n<hr>")
        rendered.enumerateAttribute(
            .font, in: NSRange(location: 0, length: rendered.length)
        ) { value, _, _ in
            XCTAssertEqual(value as? NSFont, body)
        }
    }

    // MARK: - Tables

    func testATablesRowsAreLinesAndItsCellsStayApart() {
        assertRenders([
            Case("sightings under two headings",
                 "| Bird | Seen |\n|---|---|\n| wren | 4 |\n| heron | 27 |",
                 "Bird | Seen\nwren | 4\nheron | 27"),
            Case("blank cells still hold their columns",
                 "| a | b | c |\n|---|---|---|\n| 1 |   | 3 |\n|   | 2 |   |",
                 "a | b | c\n1 |  | 3\n | 2 | "),
            Case("nothing at all between two pipes",
                 "| a | b | c |\n|---|---|---|\n| 1 || 3 |",
                 "a | b | c\n1 |  | 3"),
            Case("a row with too few cells",
                 "| a | b | c |\n|---|---|---|\n| 1 |",
                 "a | b | c\n1 |  | "),
            Case("an empty row of one column is still a line",
                 "| h |\n|---|\n|   |\n| x |", "h\n\nx"),
            Case("a caret alone in a cell",
                 "| op | does |\n|---|---|\n| ^ | power |",
                 "op | does\n^ | power"),
            Case("a pipe behind a backslash stays in its cell",
                 "| a |\n|---|\n| x \\| y |", "a\nx | y"),
            Case("no rows under the header",
                 "| a | b |\n|---|---|", "a | b"),
            Case("punctuation in a cell",
                 "| flag |\n|---|\n| --force \"now\" |",
                 "flag\n--force \"now\""),
            Case("HTML in a cell",
                 "| type |\n|---|\n| Vec<String> |", "type\nVec<String>"),
            Case("between paragraphs",
                 "before\n\n| a |\n|---|\n| 1 |\n\nafter",
                 "before\na\n1\nafter"),
            Case("in a list item",
                 "- item\n\n  | a | b |\n  |---|---|\n  | 1 | 2 |\n- next",
                 "•\titem\na | b\n1 | 2\n•\tnext"),
            Case("as a list item's first block",
                 "- | a | b |\n  |---|---|\n  | 1 | 2 |",
                 "•\ta | b\n1 | 2"),
            Case("in a quote", "> | a |\n> |---|\n> | 1 |", "a\n1"),
        ])
    }

    func testATablesHeaderIsBoldAndACellKeepsItsStylingAndLinks() {
        let source = """
        | name | where |
        |---|---|
        | **apple** | [shop](https://example.com/a) or https://example.com/b |
        """
        assertRenders([
            Case("links in a cell", source,
                 "name | where\napple | shop or https://example.com/b",
                 [Link("shop", "https://example.com/a"),
                  Link("https://example.com/b", "https://example.com/b")]),
        ])
        XCTAssertEqual(
            bold(in: MarkdownAttributedText.attributed(source)),
            ["name | where", "apple"]
        )
    }

    // MARK: - Spacing

    func testATableOrAnHTMLBlockStandsClearAfterItsLastLineAlone() {
        for (source, spacings) in [
            ("| a |\n|---|\n| 1 |\n| 2 |\n\nend", [3, 3, 8, 8]),
            ("| a |\n|---|\n\nend", [8, 8]),
            ("<memo>\nLunch is at noon.\n</memo>\n\nend", [0, 0, 8, 8]),
            ("<hr>\n\nend", [8, 8]),
        ] as [(String, [CGFloat])] {
            let lines = lineStyles(of: MarkdownAttributedText.attributed(source))
            XCTAssertEqual(lines.map(\.paragraphSpacing), spacings, source)
        }
    }

    func testACodeBlocksLinesAreOneIndentedBlockInTheCodeFont() {
        let body = NSFont.systemFont(ofSize: 13)
        let code = "if a {\n\n    b()\n}"
        let rendered = MarkdownAttributedText.attributed(
            "```\n\(code)\n```\n\nend", bodyFont: body
        )
        XCTAssertEqual(rendered.string, "\(code)\nend")
        let lines = lineStyles(of: rendered)
        XCTAssertEqual(lines.map(\.paragraphSpacing), [0, 0, 0, 8, 8])
        XCTAssertEqual(lines.map(\.firstLineHeadIndent), [16, 16, 16, 16, 0])
        XCTAssertEqual(lines.map(\.headIndent), [16, 16, 16, 16, 0])
        rendered.enumerateAttribute(
            .font, in: NSRange(location: 0, length: (code as NSString).length)
        ) { value, _, _ in
            XCTAssertEqual(
                value as? NSFont,
                NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            )
        }
    }

    func testACodeBlockOfOneLineOrHeldByAnotherKeepsItsStyle() {
        // Each line's spacing, first line's indent and wrapped lines' indent.
        for (source, expected) in [
            ("```\na\n```", [[8, 16, 16]]),
            ("- ```\n  a\n  b\n  ```", [[3, 18, 36], [3, 18, 36]]),
            ("> ```\n> a\n> b\n> ```", [[8, 16, 16], [8, 16, 16]]),
        ] as [(String, [[CGFloat]])] {
            let lines = lineStyles(of: MarkdownAttributedText.attributed(source))
            XCTAssertEqual(
                lines.map {
                    [$0.paragraphSpacing, $0.firstLineHeadIndent, $0.headIndent]
                },
                expected, source
            )
        }
    }

    func testAnEmptyCodeBlockAddsNoLine() {
        assertRenders([
            Case("between paragraphs", "a\n\n```\n```\n\nb", "a\nb"),
            Case("alone, it shows as typed", "```\n```", "```\n```"),
        ])
    }

    func testATableOrAnHTMLBlockIsIndentedWithWhatHoldsIt() {
        for (source, first, rest) in [
            ("- a\n\n  | b |\n  |---|\n  | 1 |", 18, 36),
            ("- a\n\n  <memo>\n  b\n  </memo>", 18, 36),
            ("> | a |\n> |---|\n> | 1 |", 16, 16),
            ("> <memo>\n> a\n> </memo>", 16, 16),
        ] as [(String, CGFloat, CGFloat)] {
            for style in lineStyles(of: MarkdownAttributedText.attributed(source)) {
                XCTAssertEqual(style.firstLineHeadIndent, first, source)
                XCTAssertEqual(style.headIndent, rest, source)
            }
        }
    }

    // MARK: - List markers

    func testAWideMarkerKeepsItsWordsOnItsLine() {
        let body = NSFont.systemFont(ofSize: 13)
        let words = "mend the gate before the rain comes back at the weekend"
        for marker in ["1. [x]", "10. [ ]", "100."] {
            let text = MarkdownAttributedText.attributed(
                "\(marker) \(words)", bodyFont: body
            )
            let size = NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
            let storage = NSTextStorage(attributedString: text)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: size)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)

            func top(ofCharacterAt index: Int) -> CGFloat {
                layout.lineFragmentRect(
                    forGlyphAt: layout.glyphIndexForCharacter(at: index),
                    effectiveRange: nil
                ).minY
            }
            let first = (text.string as NSString).range(of: "mend").location
            XCTAssertEqual(top(ofCharacterAt: first), top(ofCharacterAt: 0), marker)
            // A surface sized from the measure cuts off whatever it missed.
            XCTAssertEqual(
                text.boundingRect(
                    with: size,
                    options: [.usesLineFragmentOrigin, .usesFontLeading]
                ).height,
                layout.usedRect(for: container).height,
                accuracy: 2, marker
            )
        }
    }

    func testANestedListStartsWhereItsParentsTextDoes() throws {
        let rendered = MarkdownAttributedText.attributed(
            "10. [ ] outer\n    - inner\n11. [ ] next\n\nbetween\n\n- one\n  - two"
        )
        func style(at words: String) throws -> NSParagraphStyle {
            let found = (rendered.string as NSString).range(of: words)
            return try XCTUnwrap(rendered.attribute(
                .paragraphStyle, at: found.location, effectiveRange: nil
            ) as? NSParagraphStyle)
        }

        let outer = try style(at: "outer")
        XCTAssertGreaterThan(outer.headIndent, 36)
        XCTAssertEqual(try style(at: "inner").firstLineHeadIndent, outer.headIndent)
        XCTAssertEqual(try style(at: "next").firstLineHeadIndent, 18)
        for (words, marker, text) in [
            ("one", 18, 36),
            ("two", 36, 54),
        ] as [(String, CGFloat, CGFloat)] {
            let drawn = try style(at: words)
            XCTAssertEqual(drawn.firstLineHeadIndent, marker, words)
            XCTAssertEqual(drawn.headIndent, text, words)
            XCTAssertEqual(drawn.tabStops.map(\.location), [text], words)
        }
    }

    // MARK: - Headings

    func testAHeadingKeepsItsItalicAndCode() throws {
        let body = NSFont.systemFont(ofSize: 13)
        let rendered = MarkdownAttributedText.attributed(
            "## plain *leaning* `typed` *`both`* [far](https://example.com/h)",
            bodyFont: body
        )
        XCTAssertEqual(rendered.string, "plain leaning typed both far")
        let ns = rendered.string as NSString
        func font(at words: String) throws -> NSFont {
            try XCTUnwrap(rendered.attribute(
                .font, at: ns.range(of: words).location, effectiveRange: nil
            ) as? NSFont)
        }

        XCTAssertEqual(try font(at: "plain"), NSFont.boldSystemFont(ofSize: 18))
        for (words, italic, fixed) in [
            ("leaning", true, false),
            ("typed", false, true),
            ("both", true, true),
        ] {
            let drawn = try font(at: words)
            let traits = drawn.fontDescriptor.symbolicTraits
            XCTAssertTrue(traits.contains(.bold), words)
            XCTAssertEqual(traits.contains(.italic), italic, words)
            XCTAssertEqual(drawn.isFixedPitch, fixed, words)
            XCTAssertEqual(drawn.pointSize, 18, words)
        }
        XCTAssertEqual(
            rendered.attribute(
                .link, at: ns.range(of: "far").location, effectiveRange: nil
            ) as? URL,
            URL(string: "https://example.com/h")
        )
    }

    // MARK: - Strikethrough

    func testStrikethroughIsStruckThrough() {
        let mixed = "keep ~~drop **this** [link](https://example.com/a)~~ keep"
        assertRenders([
            Case("two tildes", "~~cancelled~~", "cancelled"),
            Case("around bold and a link", mixed, "keep drop this link keep",
                 [Link("link", "https://example.com/a")]),
            Case("one tilde", "~one~", "one"),
            Case("the tildes of two paths", "~/src and ~/bin", "~/src and ~/bin"),
            Case("in a cell", "| a |\n|---|\n| ~~x~~ y |", "a\nx y"),
        ])
        XCTAssertEqual(
            struck(in: MarkdownAttributedText.attributed("~~cancelled~~")),
            ["cancelled"]
        )
        let rendered = MarkdownAttributedText.attributed(mixed)
        XCTAssertEqual(struck(in: rendered), ["drop this link"])
        XCTAssertEqual(bold(in: rendered), ["this"])
        XCTAssertEqual(
            struck(in: MarkdownAttributedText.attributed("~one~")), ["one"]
        )
        XCTAssertEqual(
            struck(in: MarkdownAttributedText.attributed("~/src and ~/bin")), []
        )
        XCTAssertEqual(
            struck(in: MarkdownAttributedText.attributed("| a |\n|---|\n| ~~x~~ y |")),
            ["x"]
        )
    }

    // MARK: - Numbered lists

    func testANumberedListStartsWhereItWasToldTo() {
        assertRenders([
            Case("from five", "5. fifth", "5.\tfifth"),
            Case("from nothing", "0. zero", "0.\tzero"),
            Case("counting on", "3. c\n4. d", "3.\tc\n4.\td"),
            Case("split by a paragraph",
                 "1. one\n\nbetween\n\n2. two",
                 "1.\tone\nbetween\n2.\ttwo"),
            Case("a repeated number past one stays repeated",
                 "2. a\n2. b", "2.\ta\n2.\tb"),
            Case("nested", "1. a\n\n   7. b", "1.\ta\n7.\tb"),
            Case("a skipped number is counted, not copied",
                 "1. a\n3. b", "1.\ta\n2.\tb"),
            Case("a numbered task keeps its number beside its box",
                 "5. [x] done\n6. [ ] next\n7. last",
                 "5. ☑\tdone\n6. ☐\tnext\n7.\tlast"),
            Case("a bulleted task is its box alone",
                 "- [x] done\n- [ ] next", "☑\tdone\n☐\tnext"),
        ])
    }

    func testAListThatStartsPastOneKeepsEachNumberAsTyped() {
        assertRenders([
            Case("past a gap", "14. Mon\n16. Wed", "14.\tMon\n16.\tWed"),
            Case("from five", "5. oat\n9. rye", "5.\toat\n9.\trye"),
            Case("from nothing", "0. oat\n6. rye", "0.\toat\n6.\trye"),
            Case("with brackets", "7) oat\n9) rye", "7.\toat\n9.\trye"),
            Case("with tabs", "4.\toat\n9.\trye", "4.\toat\n9.\trye"),
            Case("with leading zeros",
                 "007. oat\n009. rye", "007.\toat\n009.\trye"),
            Case("beside checkboxes",
                 "8. [x] oat\n2. [ ] rye", "8. ☑\toat\n2. ☐\trye"),
            Case("in a quote", "> 4. oat\n> 8. rye", "4.\toat\n8.\trye"),
            Case("in a bulleted item",
                 "- box\n\n  3. oat\n  9. rye", "•\tbox\n3.\toat\n9.\trye"),
            Case("in a numbered item",
                 "6. oat\n\n   3. rye\n   3. bran\n2. corn",
                 "6.\toat\n3.\trye\n3.\tbran\n2.\tcorn"),
            Case("around an empty item",
                 "6. oat\n9.\n12. rye", "6.\toat\n9.\t\n12.\trye"),
            Case("with Windows line ends",
                 "4. oat\r\n9. rye", "4.\toat\n9.\trye"),
            Case("behind a byte order mark",
                 "\u{FEFF}4. oat\n9. rye", "4.\toat\n9.\trye"),
        ])
    }

    func testAListThatStartsAtOneCountsOn() {
        assertRenders([
            Case("past a gap", "1. oat\n4. rye", "1.\toat\n2.\trye"),
            Case("in a quote", "> 1. oat\n> 8. rye", "1.\toat\n2.\trye"),
        ])
    }

    // MARK: - Code under a list item

    func testCodeIndentedWithATabKeepsItsLinesAsTyped() {
        assertRenders([
            Case("under a bullet and a space",
                 "- oat\n\t```\n\tcut one\n\tcut two\n\t```",
                 "•\toat\ncut one\ncut two"),
            Case("under a checkbox, after a blank line",
                 "- [x] oat\n\n\t```\n\tcut\n\t```", "☑\toat\ncut"),
            Case("a deeper indent and a blank line stay",
                 "+ oat\n\n\t~~~\n\tif rye\n\n\t\tmill\n\t~~~",
                 "•\toat\nif rye\n\n\tmill"),
            Case("a fence never closed",
                 "- oat\n\t```\n\tcut", "•\toat\ncut"),
            Case("under a bullet and a tab",
                 "-\toat\n\t```\n\tcut\n\t```", "•\toat\ncut"),
            Case("under a number and a tab, nested",
                 "1.\toat\n\t1.\trye\n\t\t```\n\t\tcut\n\t\t```",
                 "1.\toat\n1.\trye\ncut"),
            Case("a second paragraph stays one",
                 "-\toat\n\n\trye", "•\toat\nrye"),
            Case("no lines between the fences",
                 "- oat\n\t```\n\t```", "•\toat"),
            Case("indented code that shows a fence",
                 "-\toat\n\n\t\t```\n\t\trye", "•\toat\n```\nrye"),
            Case("a line indented with spaces among them",
                 "- oat\n\t```\n\tcut\n  end\n\t```", "•\toat\ncut\nend"),
            // Two columns of the second tab are code, and draw as spaces.
            Case("indented code with no fence, two tabs in",
                 "- oat\n\n\t\tcut one\n\t\tcut two",
                 "•\toat\n  cut one\n  cut two"),
        ])
    }

    // MARK: - The word after a fence

    func testAWordAfterAFenceThatIsNoLanguageShowsWithItsLine() {
        assertRenders([
            Case("a file and its lines",
                 "```9:12:lib/oat.rb\nrye\n```", "```9:12:lib/oat.rb\nrye"),
            Case("a brace", "```{\nrye\n```", "```{\nrye"),
            Case("a setting", "```n=2\nrye\n```", "```n=2\nrye"),
            Case("a call", "```peel()\nrye\n```", "```peel()\nrye"),
            Case("a file name", "```oat.rb\nrye\n```", "```oat.rb\nrye"),
            Case("two words", "``` swift ui\nrye\n```", "``` swift ui\nrye"),
            Case("four backticks", "````{r}\nrye\n````", "````{r}\nrye"),
            Case("tildes never closed", "~~~run me\nrye", "~~~run me\nrye"),
            Case("backticks never closed", "```n=3\nrye", "```n=3\nrye"),
            Case("no code under it", "```k=v\n```\n\nrye", "```k=v\nrye"),
            Case("in a quote", "> ```n=2\n> rye\n> ```", "```n=2\nrye"),
            Case("on a marker's line",
                 "- ```n=2\n  rye\n  ```", "•\t```n=2\nrye"),
        ])
    }

    func testALanguageAfterAFenceIsNotShown() {
        assertRenders([
            Case("letters", "```swift\nlet oat = 1\n```", "let oat = 1"),
            Case("plus signs", "```c++\nlong oat;\n```", "long oat;"),
            Case("a hash", "```c#\nvar oat;\n```", "var oat;"),
            Case("a hyphen", "```objective-c\nid oat;\n```", "id oat;"),
            Case("an underscore and a digit",
                 "```shell_2\nls\n```", "ls"),
            Case("with spaces round it", "``` swift  \noat\n```", "oat"),
        ])
    }

    func testAShownFenceLineIsNotInTheCodeFont() {
        let body = NSFont.systemFont(ofSize: 13)
        let rendered = MarkdownAttributedText.attributed(
            "```n=2\nrye\n```", bodyFont: body
        )
        XCTAssertEqual(
            rendered.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
            body
        )
        XCTAssertEqual(
            rendered.attribute(
                .font, at: rendered.length - 1, effectiveRange: nil
            ) as? NSFont,
            NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        )
        XCTAssertEqual(
            lineStyles(of: rendered).map(\.firstLineHeadIndent), [0, 16]
        )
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

    private func lineStyles(of text: NSAttributedString) -> [NSParagraphStyle] {
        let ns = text.string as NSString
        var styles: [NSParagraphStyle] = []
        ns.enumerateSubstrings(
            in: NSRange(location: 0, length: ns.length), options: .byParagraphs
        ) { _, range, _, _ in
            let style = text.attribute(
                .paragraphStyle, at: range.location, effectiveRange: nil
            ) as? NSParagraphStyle
            styles.append(style ?? .default)
        }
        return styles
    }

    private func bold(in text: NSAttributedString) -> [String] {
        stretches(of: text) {
            ($0[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true
        }
    }

    private func struck(in text: NSAttributedString) -> [String] {
        stretches(of: text) { $0[.strikethroughStyle] != nil }
    }

    /// The unbroken stretches of text whose attributes pass, in order.
    private func stretches(
        of text: NSAttributedString,
        where passes: ([NSAttributedString.Key: Any]) -> Bool
    ) -> [String] {
        var ranges: [NSRange] = []
        text.enumerateAttributes(
            in: NSRange(location: 0, length: text.length)
        ) { attributes, range, _ in
            guard passes(attributes) else { return }
            if let last = ranges.last, NSMaxRange(last) == range.location {
                ranges[ranges.count - 1] = NSUnionRange(last, range)
            } else {
                ranges.append(range)
            }
        }
        return ranges.map { text.attributedSubstring(from: $0).string }
    }
}
