import SwiftUI

/// One tab of a Settings window's strip: an id, its title and an SF Symbol.
public struct SettingsTabItem: Hashable, Sendable {
    /// What `selection` and `select` name the tab by.
    public let id: String
    /// The words under the icon.
    public let title: String
    /// An SF Symbol's name.
    public let icon: String

    /// A tab.
    public init(id: String, title: String, icon: String) {
        self.id = id
        self.title = title
        self.icon = icon
    }
}

/// The strip of icon tabs across the top of a Settings window, with the divider
/// under it: padded 16 across, 8 above, 4 below. With `tabWidth`, tabs keep that
/// width from the left; without, they share the strip.
public struct SettingsTabStrip: View {
    private let tabs: [SettingsTabItem]
    private let selection: String
    private let tabWidth: CGFloat?
    private let select: (String) -> Void

    /// A strip with the tab named `selection` picked; `select` gets a clicked tab's id.
    public init(tabs: [SettingsTabItem], selection: String, tabWidth: CGFloat? = nil,
                select: @escaping (String) -> Void) {
        self.tabs = tabs
        self.selection = selection
        self.tabWidth = tabWidth
        self.select = select
    }

    /// The tabs and the divider.
    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(tabs, id: \.id) { tab in
                    SettingsTabButton(title: tab.title, icon: tab.icon, isSelected: tab.id == selection) {
                        select(tab.id)
                    }
                    .frame(width: tabWidth)
                }
                if tabWidth != nil { Spacer(minLength: 0) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 4)

            Divider()
        }
    }
}

/// One button in the strip: icon over title, the selected one on a subtle fill.
public struct SettingsTabButton: View {
    private let title: String
    private let icon: String
    private let isSelected: Bool
    private let action: () -> Void

    /// A button that runs `action` when clicked.
    public init(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.isSelected = isSelected
        self.action = action
    }

    /// The icon over the title.
    public var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                    .frame(height: 22)
                Text(title)
                    .font(.system(size: 10))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(isSelected ? .primary : .secondary)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.primary.opacity(0.1) : Color.clear)
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
