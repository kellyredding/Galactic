import AppKit
import Markdown

/// Markdown as styled text, for a surface that is not a web view.
///
/// The second emitter over `MarkdownDocument`'s parse. A reader shows markdown
/// in a `WKWebView` and gets HTML; an item body or a hover tooltip shows it in
/// an `NSTextView` and gets this. Same parse, so the two cannot disagree about
/// what the document *is* — only about how to draw it.
///
/// ### Why not Foundation's markdown support
///
/// `AttributedString(markdown:)` produces a flat run sequence annotated with
/// `presentationIntent`, and recovering block structure from it means grouping
/// contiguous runs by intent identity and inferring nesting from how many list
/// components a run happens to carry. It works, and it was what one app used —
/// but it is a second parser, and a second parser is a second opinion. Walking
/// the tree the reader already parsed costs about the same and removes the
/// possibility of the two rendering the same document differently.
///
/// It is also simply better informed. A task item is `ListItem.checkbox` here,
/// where the flat form left it as the literal characters `[x] ` at the head of
/// the text — detectable only by prefix-matching, and indistinguishable from a
/// list item that genuinely begins with a bracket.
public enum MarkdownAttributedText {

    /// Render markdown as styled text.
    ///
    /// `bodyFont` sets the scale everything else is derived from — heading
    /// sizes step up from it, code blocks match its size in a monospaced face.
    /// Taken as a parameter because a tooltip and a document body want
    /// different scales from the same markup.
    public static func attributed(
        _ markdown: String,
        bodyFont: NSFont = NSFont.preferredFont(forTextStyle: .body)
    ) -> NSAttributedString {
        var visitor = MarkdownAttributedVisitor(
            source: markdown, bodyFont: bodyFont
        )
        let out = visitor.visit(MarkdownDocument.parse(markdown))
        return out.length > 0 ? out : plain(markdown, bodyFont: bodyFont)
    }

    /// Nothing rendered — an empty document, or one made entirely of nodes
    /// this visitor draws as nothing. Showing the source is better than
    /// showing a blank.
    static func plain(_ s: String, bodyFont: NSFont) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            .font: bodyFont,
            .foregroundColor: NSColor.labelColor,
        ])
    }
}

/// Walks a parsed document and builds styled text.
///
/// Internal for the same reason the HTML emitter is: conforming publicly to
/// `MarkupVisitor` would oblige every visit method to be public. The door is
/// `MarkdownAttributedText.attributed`.
struct MarkdownAttributedVisitor: MarkupVisitor {
    typealias Result = NSAttributedString

    let bodyFont: NSFont

    /// For what the parse doesn't keep of what was typed.
    private let lines: [Substring]

    /// Where the next list's markers start: inside a list, where its text does.
    /// Held rather than derived, because a list item cannot see its own ancestry.
    private var listIndent: CGFloat = 18

    init(source: String, bodyFont: NSFont) {
        self.bodyFont = bodyFont
        lines = source.split(omittingEmptySubsequences: false) {
            $0 == "\n" || $0 == "\r\n" || $0 == "\r"
        }
    }

    // MARK: - Blocks

    mutating func defaultVisit(_ markup: any Markup) -> NSAttributedString {
        joinChildren(of: markup)
    }

    mutating func visitDocument(_ document: Document) -> NSAttributedString {
        joinBlocks(document.children.map { visit($0) })
    }

    mutating func visitParagraph(_ paragraph: Paragraph) -> NSAttributedString {
        paragraphStyled(joinChildren(of: paragraph), style: blockStyle())
    }

    mutating func visitHeading(_ heading: Heading) -> NSAttributedString {
        let size = bodyFont.pointSize + headingBump(heading.level)
        let text = restyled(joinChildren(of: heading)) { font in
            let bold = font.isFixedPitch
                ? NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
                : NSFont.boldSystemFont(ofSize: size)
            return font.fontDescriptor.symbolicTraits.contains(.italic)
                ? NSFontManager.shared.convert(bold, toHaveTrait: .italicFontMask)
                : bold
        }
        let style = blockStyle()
        style.paragraphSpacingBefore = 10
        style.paragraphSpacing = 4
        return paragraphStyled(text, style: style)
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> NSAttributedString {
        // Trailing newline dropped: a fenced block's source always carries
        // one, and the join between blocks supplies the separation.
        var code = codeBlock.code
        if code.hasSuffix("\n") { code.removeLast() }
        if !codeBlock.code.isEmpty {
            code = withoutFenceIndent(code, of: codeBlock)
        }

        let text = linesStyled(NSAttributedString(string: code, attributes: [
            .font: NSFont.monospacedSystemFont(
                ofSize: bodyFont.pointSize, weight: .regular
            ),
            .foregroundColor: NSColor.labelColor,
        ]), spacing: 0, indent: 16)

        // Only a language is left unshown: anything else was there to be read.
        guard let word = codeBlock.language, !isLanguage(word) else { return text }
        let fence = typed(from: codeBlock.range?.lowerBound) ?? "```\(word)"
        return joinBlocks([
            paragraphStyled(
                inline(fence.trimmingCharacters(in: .whitespaces), font: bodyFont),
                style: blockStyle()
            ),
            text,
        ])
    }

    private func isLanguage(_ word: String) -> Bool {
        word.allSatisfy { $0.isLetter || $0.isNumber || "+#-_".contains($0) }
    }

    /// The parser counts a tab before a fence as one column, however much of it
    /// the list item left, so a space nobody typed can lead each line. A line
    /// indented as its fence was is exactly what follows that indent.
    private func withoutFenceIndent(
        _ code: String, of block: CodeBlock
    ) -> String {
        guard let start = block.range?.lowerBound,
              let fence = typed(from: start),
              fence.hasPrefix("```") || fence.hasPrefix("~~~"),
              // An indented block that shows a fence starts at its own first line.
              !code.hasPrefix(fence)
        else { return code }
        let indent = String(
            decoding: lines[start.line - 1].utf8.prefix(start.column - 1),
            as: UTF8.self
        )
        guard indent.contains("\t") else { return code }
        return code.split(separator: "\n", omittingEmptySubsequences: false)
            .enumerated()
            .map { offset, line in
                let next = start.line + offset
                guard next < lines.count, lines[next].hasPrefix(indent) else {
                    return String(line)
                }
                return String(lines[next].dropFirst(indent.count))
            }
            .joined(separator: "\n")
    }

    /// The rest of a line from where a block starts. The parser counts a column
    /// in UTF-8 bytes.
    private func typed(from start: SourceLocation?) -> String? {
        guard let start, lines.indices.contains(start.line - 1) else { return nil }
        return String(
            decoding: lines[start.line - 1].utf8.dropFirst(start.column - 1),
            as: UTF8.self
        )
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) -> NSAttributedString {
        let text = NSMutableAttributedString(
            attributedString: joinBlocks(blockQuote.children.map { visit($0) })
        )
        text.addAttribute(
            .foregroundColor,
            value: NSColor.secondaryLabelColor,
            range: text.whole
        )
        let style = blockStyle()
        style.firstLineHeadIndent = 16
        style.headIndent = 16
        text.addAttribute(.paragraphStyle, value: style, range: text.whole)
        return text
    }

    mutating func visitUnorderedList(_ list: UnorderedList) -> NSAttributedString {
        visitList(list, numbers: nil)
    }

    mutating func visitOrderedList(_ list: OrderedList) -> NSAttributedString {
        visitList(list, numbers: numbers(of: list))
    }

    /// A list that starts at 1 asks to be counted. Any other start was meant, so
    /// each number shows as typed, or as counted where it can't be read.
    private func numbers(of list: OrderedList) -> [String] {
        list.listItems.enumerated().map { offset, item in
            let counted = String(Int(list.startIndex) + offset)
            return list.startIndex == 1 ? counted : typedNumber(of: item) ?? counted
        }
    }

    private func typedNumber(of item: ListItem) -> String? {
        guard let line = typed(from: item.range?.lowerBound) else { return nil }
        let digits = line.prefix { "0123456789".contains($0) }
        let mark = line.dropFirst(digits.count).first
        guard !digits.isEmpty, mark == "." || mark == ")" else { return nil }
        return String(digits)
    }

    /// `numbers` is an ordered list's, item by item, and nil for a bulleted one.
    private mutating func visitList(
        _ list: any ListItemContainer & Markup,
        numbers: [String]?
    ) -> NSAttributedString {
        let indent = listIndent
        // A marker wider than its tab stop drops the text two lines, and
        // `boundingRect` then measures short.
        let widest = list.listItems.enumerated().map { offset, item -> CGFloat in
            let words = marker(for: item, number: numbers?[offset]).dropLast()
            return (String(words) as NSString)
                .size(withAttributes: [.font: bodyFont]).width
        }.max() ?? 0
        let tab = indent + max(18, ceil(widest) + 4)
        listIndent = tab
        defer { listIndent = indent }

        var rendered: [NSAttributedString] = []
        for (offset, item) in list.listItems.enumerated() {
            let style = blockStyle()
            style.paragraphSpacing = 3
            style.firstLineHeadIndent = indent
            style.headIndent = tab
            style.tabStops = [
                NSTextTab(textAlignment: .left, location: tab),
            ]

            let marker = NSAttributedString(
                string: self.marker(for: item, number: numbers?[offset]),
                attributes: [
                    .font: bodyFont,
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: style,
                ]
            )
            let body = NSMutableAttributedString(attributedString: marker)
            // This level's indent goes on the item's own blocks, whose styles
            // would otherwise override it, but not on a list nested in the
            // item, which has already indented itself one level further.
            let blocks = item.children.map { child -> NSAttributedString in
                let block = visit(child)
                return child is ListItemContainer
                    ? block : paragraphStyled(block, style: style)
            }
            body.append(joinBlocks(blocks))
            rendered.append(body)
        }
        return joinBlocks(rendered)
    }

    /// A bullet or an ordinal. A task's checkbox takes the bullet's place, and
    /// stands beside an ordinal.
    private func marker(for item: ListItem, number: String?) -> String {
        let box: String
        switch item.checkbox {
        case .checked: box = "☑"
        case .unchecked: box = "☐"
        case .none: return number.map { "\($0).\t" } ?? "•\t"
        }
        return number.map { "\($0). \(box)\t" } ?? "\(box)\t"
    }

    mutating func visitTable(_ table: Markdown.Table) -> NSAttributedString {
        let out = NSMutableAttributedString(
            attributedString: restyled(tableRow(table.head.cells)) {
                NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask)
            }
        )
        // Not `joinBlocks`, which would drop a row whose only cell is empty.
        for row in table.body.rows {
            out.append(inline("\n", font: bodyFont))
            out.append(tableRow(row.cells))
        }
        return linesStyled(out, spacing: 3)
    }

    private mutating func tableRow(
        _ cells: some Sequence<Markdown.Table.Cell>
    ) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (column, cell) in cells.enumerated() {
            if column > 0 { out.append(inline(" | ", font: bodyFont)) }
            // The parse empties a lone `^`, reading it as part of the cell above.
            out.append(cell.rowspan == 0
                ? inline("^", font: bodyFont) : joinChildren(of: cell))
        }
        return out
    }

    /// Leaving HTML out would lose what was typed.
    mutating func visitHTMLBlock(_ html: HTMLBlock) -> NSAttributedString {
        var source = html.rawHTML
        if source.hasSuffix("\n") { source.removeLast() }
        return linesStyled(
            linkingBareAddresses(in: source, of: html), spacing: 0
        )
    }

    mutating func visitThematicBreak(_: ThematicBreak) -> NSAttributedString {
        NSAttributedString(string: "————", attributes: [
            .font: bodyFont,
            .foregroundColor: NSColor.tertiaryLabelColor,
            .paragraphStyle: blockStyle(),
        ])
    }

    // MARK: - Inlines

    /// Plain text, with any bare URL in it that `OpenableAddress` allows
    /// linked.
    ///
    /// The autolink lands here rather than in `MarkdownDocument`, which would
    /// reach the HTML emitter too and so change what a reader shows — a
    /// separate surface, with its own annotation and text-selection behaviour
    /// to answer for. `MarkdownAutolink` is deliberately emitter-agnostic so
    /// that decision stays reversible; the asymmetry is scope, not principle.
    mutating func visitText(_ text: Markdown.Text) -> NSAttributedString {
        linkingBareAddresses(in: text.string, of: text)
    }

    private func linkingBareAddresses(
        in string: String, of markup: any Markup
    ) -> NSAttributedString {
        let plain = inline(string, font: bodyFont)
        // A link's own label is already inside a link, so autolinking it would
        // nest one address in another. `visitLink` decides what a label links
        // to: its live destination, or nothing.
        guard !isInsideLink(markup) else { return plain }

        let spans = MarkdownAutolink.spans(in: string).filter {
            OpenableAddress.url(String(string[$0.range])) != nil
        }
        guard !spans.isEmpty else { return plain }

        let out = NSMutableAttributedString(attributedString: plain)
        for span in spans {
            out.addAttribute(
                .link,
                value: markup is Markdown.Text ? span.url : OpenableAddress.url(
                    string[span.range].replacingOccurrences(of: "&amp;", with: "&")
                ) ?? span.url,
                range: NSRange(span.range, in: string)
            )
        }
        return out
    }

    private func isInsideLink(_ markup: any Markup) -> Bool {
        isInside(markup) { $0 is Link }
    }

    /// Walked rather than tracked, because emphasis and strong nest in between:
    /// the text of `[**https://example.com**](…)` has a `Strong` for a parent,
    /// not the `Link`.
    private func isInside(
        _ markup: any Markup, _ matches: (any Markup) -> Bool
    ) -> Bool {
        var ancestor = markup.parent
        while let node = ancestor {
            if matches(node) { return true }
            ancestor = node.parent
        }
        return false
    }

    mutating func visitStrong(_ strong: Strong) -> NSAttributedString {
        restyled(joinChildren(of: strong)) {
            NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask)
        }
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) -> NSAttributedString {
        restyled(joinChildren(of: emphasis)) {
            NSFontManager.shared.convert($0, toHaveTrait: .italicFontMask)
        }
    }

    mutating func visitStrikethrough(
        _ strikethrough: Strikethrough
    ) -> NSAttributedString {
        let out = NSMutableAttributedString(
            attributedString: joinChildren(of: strikethrough)
        )
        out.addAttribute(
            .strikethroughStyle,
            value: NSUnderlineStyle.single.rawValue,
            range: out.whole
        )
        return out
    }

    mutating func visitInlineHTML(_ html: InlineHTML) -> NSAttributedString {
        linkingBareAddresses(in: html.rawHTML, of: html)
    }

    mutating func visitInlineCode(_ code: InlineCode) -> NSAttributedString {
        inline(
            code.code,
            font: NSFont.monospacedSystemFont(
                ofSize: bodyFont.pointSize, weight: .regular
            )
        )
    }

    /// Live where `OpenableAddress` allows the destination. Otherwise plain:
    /// `<address>` as written, else `label (address)`, or the address alone
    /// where the label is missing or the same. With no address it is no link,
    /// and shows as typed.
    mutating func visitLink(_ link: Link) -> NSAttributedString {
        let text = NSMutableAttributedString(
            attributedString: joinChildren(of: link)
        )
        // A `<...>` address in the label parses as a link of its own.
        text.removeAttribute(.link, range: text.whole)
        guard let destination = link.destination, !destination.isEmpty else {
            text.insert(inline("[", font: bodyFont), at: 0)
            text.append(inline(emptyTail(of: link) ?? "]()", font: bodyFont))
            return text
        }
        // In a picture's name, or in brackets that made no link, it isn't live.
        let isHeld = isInside(link) {
            $0 is Markdown.Image
                || ($0 as? Link).map { $0.destination?.isEmpty != false } == true
        }
        // The URL is attached and left unstyled. A text view styles `.link`
        // runs through `linkTextAttributes`, so colouring here would fight
        // whatever the host has chosen.
        if !isHeld, let url = OpenableAddress.url(destination) {
            if text.string.unicodeScalars.allSatisfy({
                $0.properties.isWhitespace
                    || $0.properties.isDefaultIgnorableCodePoint
            }) { text.setAttributedString(inline(destination, font: bodyFont)) }
            text.addAttribute(.link, value: url, range: text.whole)
            return text
        }
        // Brackets that made no link did no formatting, so they show.
        if isBracketed(link, destination: destination) {
            text.insert(inline("<", font: bodyFont), at: 0)
            text.append(inline(">", font: bodyFont))
            return text
        }
        if text.string == destination || text.string == "<\(destination)>" {
            return text
        }
        if text.length == 0 { return inline(destination, font: bodyFont) }
        text.append(inline(" (\(destination))", font: bodyFont))
        return text
    }

    /// What followed the label of a link that gave no address: `]()`, `](<>)`,
    /// `][name]` or `]`, a title included.
    private func emptyTail(of link: Link) -> String? {
        guard let end = link.range?.upperBound,
              lines.indices.contains(end.line - 1)
        else { return nil }
        let line = lines[end.line - 1].utf8
        var block = link.parent
        while let node = block, !(node is Paragraph || node is Heading) {
            block = node.parent
        }
        var column = end.column
        // Past a paragraph's first line, the parser counts as if each line's words
        // started in the first one's column. A line that leaves out its quote's or
        // item's mark is the exception: its own leading spaces are counted too.
        if let first = block?.range?.lowerBound, end.line > first.line {
            column += line.prefix { " \t>".utf8.contains($0) }.count
                + 1 - first.column
        }
        let label = link.childCount == 0
            ? link.range.map { $0.lowerBound.column + 1 }
            : link.child(at: link.childCount - 1)?.range?.upperBound.column
        guard let label, end.column > label else { return nil }
        if end.column - label == 1 { return "]" }
        let tail = String(
            decoding: line.prefix(max(0, column - 1)).suffix(end.column - label),
            as: UTF8.self
        )
        let form = #"^\](\(\s*+(<>)?+(\s++("([^"\\]|\\.)*+"|'([^'\\]|\\.)*+'"#
            + #"|\(([^()\\]|\\.)*+\)))?+\s*+\)|\[([^\[\]\\]|\\.)*+\])$"#
        return tail.range(of: form, options: .regularExpression) == nil ? nil : tail
    }

    /// Whether a link was written `<address>`: its end is one column past its
    /// label's. Columns are compared, not read from the source, because table
    /// cells and wrapped lines shift them.
    private func isBracketed(_ link: Link, destination: String) -> Bool {
        guard link.childCount == 1,
              let label = link.child(at: 0) as? Markdown.Text,
              label.string == destination
                || "mailto:\(label.string)" == destination
        else { return false }
        // The parser gives no positions in a paragraph that a table directly follows.
        guard let outer = link.range, let inner = label.range else { return true }
        return outer.upperBound.column - inner.upperBound.column == 1
    }

    /// A picture is drawn as its description, or as its address if it has none.
    /// Inside a link it adds nothing more: those words go where the link goes.
    mutating func visitImage(_ image: Markdown.Image) -> NSAttributedString {
        let text = NSMutableAttributedString(
            attributedString: joinChildren(of: image)
        )
        guard let source = image.source else { return text }
        // A pasted picture's address is the whole picture, often megabytes.
        let isData = source.prefix(5).lowercased() == "data:"
        let address = isData ? source.prefix { !";,".contains($0) } + "…" : source
        if text.length == 0 { text.append(inline(address, font: bodyFont)) }
        guard !isInsideLink(image) else { return text }
        if let url = OpenableAddress.url(source) {
            text.addAttribute(.link, value: url, range: text.whole)
        } else if !isData, text.string != source {
            text.append(inline(" (\(source))", font: bodyFont))
        }
        return text
    }

    mutating func visitSoftBreak(_: SoftBreak) -> NSAttributedString {
        inline(" ", font: bodyFont)
    }

    mutating func visitLineBreak(_: LineBreak) -> NSAttributedString {
        inline("\n", font: bodyFont)
    }

    // MARK: - Assembly

    private mutating func joinChildren(of markup: any Markup) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for child in markup.children { out.append(visit(child)) }
        return out
    }

    /// Join blocks with a newline that carries the preceding block's style, so
    /// `paragraphSpacing` applies to the gap rather than being swallowed.
    private func joinBlocks(_ blocks: [NSAttributedString]) -> NSAttributedString {
        let kept = blocks.filter { $0.length > 0 }
        let out = NSMutableAttributedString()
        for (i, block) in kept.enumerated() {
            out.append(block)
            guard i < kept.count - 1 else { continue }
            var attrs: [NSAttributedString.Key: Any] = [.font: bodyFont]
            if let style = block.attribute(
                .paragraphStyle, at: block.length - 1, effectiveRange: nil
            ) {
                attrs[.paragraphStyle] = style
            }
            out.append(NSAttributedString(string: "\n", attributes: attrs))
        }
        return out
    }

    private func inline(_ string: String, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: font,
            .foregroundColor: NSColor.labelColor,
        ])
    }

    /// Re-run every font in a rendered inline span through a transform, so
    /// nesting composes — bold inside italic keeps both.
    private func restyled(
        _ text: NSAttributedString,
        _ transform: (NSFont) -> NSFont
    ) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: text)
        out.enumerateAttribute(.font, in: out.whole) { value, range, _ in
            let font = (value as? NSFont) ?? bodyFont
            out.addAttribute(.font, value: transform(font), range: range)
        }
        return out
    }

    private func blockStyle(indent: CGFloat = 0) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 8
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        return style
    }

    private func paragraphStyled(
        _ text: NSAttributedString,
        style: NSParagraphStyle
    ) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: text)
        out.addAttribute(.paragraphStyle, value: style, range: out.whole)
        return out
    }

    /// A block of several lines, each a paragraph to AppKit: `spacing` between
    /// them, and a block's own after the last.
    private func linesStyled(
        _ text: NSAttributedString,
        spacing: CGFloat,
        indent: CGFloat = 0
    ) -> NSAttributedString {
        let within = blockStyle(indent: indent)
        within.paragraphSpacing = spacing
        let out = NSMutableAttributedString(
            attributedString: paragraphStyled(text, style: within)
        )
        let end = NSRange(location: max(0, out.length - 1), length: 0)
        out.addAttribute(
            .paragraphStyle,
            value: blockStyle(indent: indent),
            range: (out.string as NSString).paragraphRange(for: end)
        )
        return out
    }

    private func headingBump(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 8
        case 2: return 5
        case 3: return 3
        default: return 1
        }
    }
}

private extension NSAttributedString {
    var whole: NSRange { NSRange(location: 0, length: length) }
}
