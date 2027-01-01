import SwiftUI

/// The light-and-dark choice where it is seen, such as a title bar: a glyph per
/// choice in a pill, the chosen one filled.
public struct ThemeSwitcher: View {
    private let selection: ThemePreference
    private let fill: Color
    private let choose: (ThemePreference) -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    /// A switch with `selection` chosen; `choose` gets a pressed glyph's choice.
    /// `fill` is the outer pill behind all the glyphs: on a tinted title bar, give
    /// a lighter one in light and a darker one in dark.
    public init(selection: ThemePreference, fill: Color = Color.primary.opacity(0.06),
                choose: @escaping (ThemePreference) -> Void) {
        self.selection = selection
        self.fill = fill
        self.choose = choose
    }

    struct Glyph {
        let symbolName: String
        let isChosen: Bool
        let contrast: ColorSchemeContrast
        // With Increase contrast on, `.primary` is full black or white.
        var ink: HierarchicalShapeStyle { isChosen || contrast == .increased ? .primary : .secondary }
        var fill: Color { isChosen ? Color.primary.opacity(0.14) : .clear }
        // With Increase contrast on, the inks match and the fill is too faint.
        var border: Color { isChosen && contrast == .increased ? .primary : .clear }
    }

    func glyph(for choice: ThemePreference, contrast: ColorSchemeContrast) -> Glyph {
        Glyph(symbolName: choice.iconName, isChosen: selection == choice, contrast: contrast)
    }

    /// The three choices in their pill.
    public var body: some View {
        HStack(spacing: 1) {
            ForEach(ThemePreference.allCases, id: \.self) { choice in
                segment(choice)
            }
        }
        .padding(2)
        .background(Capsule().fill(fill))
    }

    private func segment(_ choice: ThemePreference) -> some View {
        let glyph = glyph(for: choice, contrast: contrast)
        return Button {
            choose(choice)
        } label: {
            Image(systemName: glyph.symbolName)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(glyph.ink)
                .frame(width: 24, height: 18)
                .background(Capsule().fill(glyph.fill))
                .overlay(Capsule().strokeBorder(glyph.border))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(choice.displayName)
        .accessibilityLabel(choice.displayName)
        .accessibilityAddTraits(glyph.isChosen ? .isSelected : [])
    }
}
