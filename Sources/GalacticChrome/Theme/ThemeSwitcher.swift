import SwiftUI

/// The light-and-dark choice where it is seen, such as a title bar: a glyph per
/// choice in a pill, the chosen one filled.
public struct ThemeSwitcher: View {
    private let selection: ThemePreference
    private let choose: (ThemePreference) -> Void

    /// A switch with `selection` filled; `choose` gets a pressed glyph's choice.
    public init(selection: ThemePreference, choose: @escaping (ThemePreference) -> Void) {
        self.selection = selection
        self.choose = choose
    }

    struct Glyph {
        let symbolName: String
        let isChosen: Bool
        var ink: HierarchicalShapeStyle { isChosen ? .primary : .secondary }
        var fill: Color { isChosen ? Color.primary.opacity(0.14) : .clear }
    }

    func glyph(for choice: ThemePreference) -> Glyph {
        Glyph(symbolName: choice.iconName, isChosen: selection == choice)
    }

    /// The three choices in their pill.
    public var body: some View {
        HStack(spacing: 1) {
            ForEach(ThemePreference.allCases, id: \.self) { choice in
                segment(choice)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }

    private func segment(_ choice: ThemePreference) -> some View {
        let glyph = glyph(for: choice)
        return Button {
            choose(choice)
        } label: {
            Image(systemName: glyph.symbolName)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(glyph.ink)
                .frame(width: 24, height: 18)
                .background(Capsule().fill(glyph.fill))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(choice.displayName)
        .accessibilityLabel(choice.displayName)
        .accessibilityAddTraits(glyph.isChosen ? .isSelected : [])
    }
}
