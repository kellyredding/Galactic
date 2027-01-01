import GalacticChrome
import SwiftUI

/// The folder names a search skips, as a card a host drops into its settings.
public struct SkippedFoldersSettingsView: View {

    @State private var list = SkippedFoldersList()

    public init() {}

    public var body: some View {
        SettingsCard(title: "Skipped Folders") {
            VStack(alignment: .leading, spacing: 10) {
                Text(
                    "The file picker and Search in Files skip folders with these "
                        + "names, wherever they are, in every app that shares "
                        + "this list."
                )
                .font(.system(size: 11))
                .foregroundColor(.secondary)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(list.names, id: \.self) { name in
                            HStack {
                                Text(name)
                                if list.homeOnly.contains(name) {
                                    Text("home only")
                                        .font(.system(size: 10))
                                        .foregroundColor(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(
                                            Color.secondary.opacity(0.15)
                                        )
                                        .cornerRadius(3)
                                }
                                Spacer()
                                Button {
                                    list.remove(name)
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                                .help("Stop skipping \"\(name)\"")
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
                .frame(maxHeight: 160)

                Divider()
                HStack {
                    TextField("Folder name to skip", text: $list.newName)
                        .onSubmit { list.add() }
                    Button("Add") { list.add() }
                        .disabled(!list.canAdd)
                }

                if let problem = list.problem {
                    Text(problem)
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                }
            }
        }
        .onAppear { list.load() }
    }
}

/// What the card shows and does, apart from the view so it needs no window.
struct SkippedFoldersList {
    private(set) var names: [String] = []
    private(set) var homeOnly: Set<String> = []
    private(set) var problem: String?
    var newName = ""

    var canAdd: Bool {
        !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static let unread =
        "Your saved names couldn't be read, so this is the built-in list."

    mutating func load() {
        names = SkippedFolders.all().sorted()
        var added: Set<String> = []
        do {
            added = try SkippedFolders.changes().added
            if problem == Self.unread { problem = nil }
        } catch {
            problem = Self.unread
        }
        // A home-only name someone added themselves is skipped everywhere.
        homeOnly = SkippedFolders.homeOnlyNames.subtracting(added)
    }

    mutating func add() {
        guard canAdd else { return }
        let name = newName
        if apply({ try SkippedFolders.skip(name) }) { newName = "" }
    }

    mutating func remove(_ name: String) {
        apply { try SkippedFolders.unskip(name) }
    }

    @discardableResult
    private mutating func apply(_ change: () throws -> Void) -> Bool {
        do {
            try change()
        } catch {
            problem = "Nothing changed: the saved list couldn't be read or written."
            return false
        }
        problem = nil
        load()
        return true
    }
}
