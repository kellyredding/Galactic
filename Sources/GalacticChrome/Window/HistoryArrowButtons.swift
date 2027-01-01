import SwiftUI

/// One history arrow: what it does in words, the keys that do the same, and
/// whether it does anything here.
public struct HistoryArrow: Equatable, Sendable {
    /// What the arrow does, for its tooltip and accessibility label.
    public var title: String
    /// The keys, as the tooltip writes them.
    public var shortcut: String
    /// A disabled arrow is drawn faint and takes no press.
    public var isEnabled: Bool

    /// An arrow.
    public init(title: String, shortcut: String, isEnabled: Bool) {
        self.title = title
        self.shortcut = shortcut
        self.isEnabled = isEnabled
    }
}

/// The back and forward chevrons of a title bar.
public struct HistoryArrowButtons: View {
    private let back: HistoryArrow
    private let forward: HistoryArrow
    private let onBack: () -> Void
    private let onForward: () -> Void

    /// The two arrows, and what a press of each does.
    public init(back: HistoryArrow, forward: HistoryArrow,
                onBack: @escaping () -> Void, onForward: @escaping () -> Void) {
        self.back = back
        self.forward = forward
        self.onBack = onBack
        self.onForward = onForward
    }

    struct Glyph {
        let arrow: HistoryArrow
        let symbolName: String
        let action: () -> Void
        var ink: HierarchicalShapeStyle { arrow.isEnabled ? .primary : .tertiary }
    }

    var backGlyph: Glyph { Glyph(arrow: back, symbolName: "chevron.backward", action: onBack) }

    var forwardGlyph: Glyph { Glyph(arrow: forward, symbolName: "chevron.forward", action: onForward) }

    /// Back, then forward.
    public var body: some View {
        HStack(spacing: 2) {
            button(backGlyph)
            button(forwardGlyph)
        }
    }

    private func button(_ glyph: Glyph) -> some View {
        Button(action: glyph.action) {
            Image(systemName: glyph.symbolName)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(glyph.ink)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!glyph.arrow.isEnabled)
        .help("\(glyph.arrow.title) (\(glyph.arrow.shortcut))")
        .accessibilityLabel(glyph.arrow.title)
    }
}
