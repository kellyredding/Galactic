import SwiftUI

/// A Settings row for a number: a field, its unit and a stepper. It edits text,
/// so an empty field can mean "the default", shown as the placeholder. `commit`
/// runs on Return, when the field loses focus, and on each step.
public struct SettingsNumberRow<Trailing: View>: View {
    private let label: String
    @Binding private var text: String
    private let placeholder: String
    private let unit: String
    private let step: Int
    private let range: ClosedRange<Int>
    private let commit: () -> Void
    private let trailing: Trailing

    @FocusState private var focused: Bool

    /// A row with `trailing` after the stepper.
    public init(label: String, text: Binding<String>, placeholder: String, unit: String, step: Int,
                range: ClosedRange<Int>, commit: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing) {
        self.label = label
        _text = text
        self.placeholder = placeholder
        self.unit = unit
        self.step = step
        self.range = range
        self.commit = commit
        self.trailing = trailing()
    }

    /// The label, then the field, unit, stepper and trailing view.
    public var body: some View {
        SettingsRow(label: label) {
            HStack(spacing: 6) {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 64)
                    .focused($focused)
                    .onSubmit(commit)
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused { commit() }
                    }
                Text(unit)
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .leading)
                Stepper("", onIncrement: { nudge(by: step) }, onDecrement: { nudge(by: -step) })
                    .labelsHidden()
                trailing
            }
        }
    }

    private func nudge(by delta: Int) {
        text = NumberStep.stepped(text, placeholder: placeholder, by: delta, in: range)
        commit()
    }
}

extension SettingsNumberRow where Trailing == EmptyView {
    /// A row with nothing after the stepper.
    public init(label: String, text: Binding<String>, placeholder: String, unit: String, step: Int,
                range: ClosedRange<Int>, commit: @escaping () -> Void) {
        self.init(label: label, text: text, placeholder: placeholder, unit: unit, step: step, range: range,
                  commit: commit) { EmptyView() }
    }
}
