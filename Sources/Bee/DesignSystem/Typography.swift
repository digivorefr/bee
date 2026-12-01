import SwiftUI

// The styles of what Bee says, in its three sizes and two inks.

extension View {
    /// A label or a caption: caption size, secondary ink.
    func captionStyle() -> some View {
        font(Theme.text(Theme.Size.caption)).foregroundStyle(Theme.inkSecondary)
    }

    /// The headline of a page, a sheet or a response: headline size, semibold, ink.
    func headlineStyle() -> some View {
        font(Theme.text(Theme.Size.headline, weight: .semibold)).foregroundStyle(Theme.ink)
    }
}

/// A sentence in caption style that wraps instead of being cut.
struct Caption: View {
    private let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .captionStyle()
            .fixedSize(horizontal: false, vertical: true)
    }
}
