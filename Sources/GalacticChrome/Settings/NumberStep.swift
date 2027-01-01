import Foundation

/// What a Settings number field's stepper does to its text.
public enum NumberStep {
    /// `text` moved by `delta` and kept in `range`; an empty field steps from its placeholder.
    public static func stepped(_ text: String, placeholder: String, by delta: Int,
                               in range: ClosedRange<Int>) -> String {
        let typed = text.trimmingCharacters(in: .whitespaces)
        let start = Double(typed.isEmpty ? placeholder : typed) ?? Double(range.lowerBound)
        let moved = min(max(start + Double(delta), Double(range.lowerBound)), Double(range.upperBound))
        // A fraction, or a number too large for an `Int`, stays as it is.
        return Int(exactly: moved).map { String($0) } ?? String(moved)
    }
}
