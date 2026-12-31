import Foundation

/// Which addresses may be opened: `http` and `https` with a host, and `mailto`
/// with something on both sides of an `@` before any `?`.
///
/// `MarkdownAttributedText` asks here which links are live, and a host asks
/// before it opens an address of its own.
///
/// `tel` isn't one: a phone number is drawn as text.
public enum OpenableAddress {

    /// The URL to open, its scheme in lowercase, or nil if this may not be
    /// opened.
    ///
    /// Pass the address itself, trimmed first and with any Markdown or HTML
    /// escapes decoded. None of that is done here, and nothing is
    /// percent-decoded. A control character anywhere means nil. Open the URL
    /// this returns, not one made again from the text.
    public static func url(_ address: String) -> URL? {
        guard !address.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control
        }), let colon = address.firstIndex(of: ":") else { return nil }

        let scheme = address[..<colon].lowercased()
        let rest = address[address.index(after: colon)...]
        guard let url = URL(string: "\(scheme):\(rest)") else { return nil }

        switch scheme {
        case "http", "https":
            return url.host?.isEmpty == false ? url : nil
        case "mailto":
            let named = rest.range(
                of: "^[^@?]+@[^@?]+", options: .regularExpression
            )
            return named != nil ? url : nil
        default:
            return nil
        }
    }
}
