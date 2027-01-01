import AppKit
import Foundation
import XCTest
@testable import Galactic

/// How far each list level is drawn in: under narrow markers, one step past its
/// parent, marker and wrapped lines alike, and nothing after the list indented.
final class MarkdownListIndentTests: XCTestCase {

    private let step: CGFloat = 18

    func testANestedBulletIsOneStepInFromItsParent() {
        let text = MarkdownAttributedText.attributed("""
        - one
          - two
            - three
        """)
        assertLevel(1, of: "one", in: text)
        assertLevel(2, of: "two", in: text)
        assertLevel(3, of: "three", in: text)
    }

    func testANestedOrdinalIsOneStepInFromItsParent() {
        let text = MarkdownAttributedText.attributed("""
        1. one
           1. two
              1. three
        """)
        assertLevel(1, of: "one", in: text)
        assertLevel(2, of: "two", in: text)
        assertLevel(3, of: "three", in: text)
    }

    /// The parent's own text, before and after its nested list, keeps the
    /// parent's level.
    func testTheParentKeepsItsLevelAroundItsNestedList() {
        let text = MarkdownAttributedText.attributed("""
        - parent
          - child

          parent again
        - sibling
        """)
        assertLevel(1, of: "parent", in: text)
        assertLevel(2, of: "child", in: text)
        assertLevel(1, of: "parent again", in: text)
        assertLevel(1, of: "sibling", in: text)
    }

    func testAParagraphAfterTheListIsNotIndented() {
        let text = MarkdownAttributedText.attributed("""
        - one
          - two

        after
        """)
        let style = paragraphStyle(of: "after", in: text)
        XCTAssertEqual(style?.firstLineHeadIndent, 0)
        XCTAssertEqual(style?.headIndent, 0)
    }

    /// Indent is attributes only; the text the shared cases compare is unchanged.
    func testNestingAddsNoCharacters() {
        XCTAssertEqual(
            MarkdownAttributedText.attributed("- one\n- two\n  - inner").string,
            "•\tone\n•\ttwo\n•\tinner"
        )
    }

    // MARK: - Helpers

    /// A level-N item's marker sits N steps in, and its text (and any wrapped
    /// line) one step further, at its tab stop.
    private func assertLevel(
        _ level: Int, of words: String, in text: NSAttributedString,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let style = paragraphStyle(of: words, in: text) else {
            return XCTFail("no paragraph style on \"\(words)\"", file: file, line: line)
        }
        let marker = CGFloat(level) * step
        XCTAssertEqual(style.firstLineHeadIndent, marker,
                       "marker of \"\(words)\"", file: file, line: line)
        XCTAssertEqual(style.headIndent, marker + step,
                       "wrapped lines of \"\(words)\"", file: file, line: line)
        XCTAssertEqual(style.tabStops.first?.location, marker + step,
                       "text of \"\(words)\"", file: file, line: line)
    }

    /// The style on the paragraph whose text after its marker is exactly
    /// `words`, so "parent" never matches "parent again".
    private func paragraphStyle(
        of words: String, in text: NSAttributedString
    ) -> NSParagraphStyle? {
        let ns = text.string as NSString
        var found: NSParagraphStyle?
        ns.enumerateSubstrings(
            in: NSRange(location: 0, length: ns.length), options: .byParagraphs
        ) { paragraph, range, _, stop in
            guard let paragraph else { return }
            let body = paragraph.split(separator: "\t", maxSplits: 1).last.map(String.init)
            guard body == words || paragraph == words, range.length > 0 else { return }
            found = text.attribute(
                .paragraphStyle, at: range.location, effectiveRange: nil
            ) as? NSParagraphStyle
            stop.pointee = true
        }
        return found
    }
}
