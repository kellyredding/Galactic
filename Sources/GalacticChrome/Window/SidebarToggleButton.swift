import SwiftUI

/// The title bar's button that shows and hides a sidebar.
public struct SidebarToggleButton: View {
    private let isVisible: Bool
    private let edge: HorizontalEdge
    private let help: String?
    private let toggle: () -> Void

    /// A button for the sidebar on `edge`; `.leading` is the left in a
    /// right-to-left layout too. Its tooltip is `help`, or else says whether a
    /// press hides the sidebar or shows it.
    public init(isVisible: Bool, edge: HorizontalEdge = .leading, help: String? = nil,
                toggle: @escaping () -> Void) {
        self.isVisible = isVisible
        self.edge = edge
        self.help = help
        self.toggle = toggle
    }

    var symbolName: String { edge == .leading ? "sidebar.left" : "sidebar.right" }

    var ink: HierarchicalShapeStyle { isVisible ? .primary : .secondary }

    var tooltip: String { help ?? (isVisible ? "Hide Sidebar" : "Show Sidebar") }

    /// The sidebar's glyph, quieter while the sidebar is away.
    public var body: some View {
        Button(action: toggle) {
            Image(systemName: symbolName)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(ink)
                .frame(width: 28, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }
}
