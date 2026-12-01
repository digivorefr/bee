import Foundation

/// An address as a person writes it, `{{placeholders}}` included, cut into its scheme, its authority and the
/// rest. Nothing is decoded or checked.
struct AddressParts {
    /// Up to and including `://`, or empty when the address names no scheme before its path.
    let scheme: Substring
    /// The user, host and port: up to the first `/`, `?` or `#` after the scheme.
    let authority: Substring
    /// The path, query and fragment.
    let rest: Substring

    init(_ address: some StringProtocol) {
        let text = Substring(address)
        // The scheme ends at the first delimiter, with `://`: one further on is in the path or the query
        // (`?next=https://…`).
        let end = text.firstIndex { "/?#".contains($0) } ?? text.endIndex
        if text[..<end].count > 1, text[..<end].hasSuffix(":"), text[end...].hasPrefix("//") {
            scheme = text[..<text.index(end, offsetBy: 2)]
        } else {
            scheme = text[text.startIndex..<text.startIndex]
        }
        let afterScheme = text[scheme.endIndex...]
        let authorityEnd = afterScheme.firstIndex { "/?#".contains($0) } ?? afterScheme.endIndex
        authority = afterScheme[..<authorityEnd]
        rest = afterScheme[authorityEnd...]
    }

    /// The authority without the user and password before an `@`.
    var hostAndPort: Substring {
        authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority
    }

    /// The user and password before an `@`, if any.
    var userInfo: Substring? {
        authority.lastIndex(of: "@").map { authority[..<$0] }
    }
}
