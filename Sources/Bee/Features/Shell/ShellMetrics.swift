import SwiftUI

/// Sizes the shell needs that `Theme` does not name yet, built on its values.
enum ShellMetrics {
    static let sidebarMinWidth: CGFloat = 240
    static let sidebarIdealWidth: CGFloat = 280
    static let sidebarMaxWidth: CGFloat = 360
    /// One step of the collections tree.
    static let indent: CGFloat = Theme.Space.l
    static let chevronColumn: CGFloat = Theme.Space.l
    static let glyphColumn: CGFloat = Theme.Space.xl
    /// Holds the longest method (`OPTIONS`) at caption size.
    static let methodColumn: CGFloat = Theme.Space.xxl + Theme.Space.xl
    /// From the text of a sidebar row to halfway to the next one: where the line of a drop is drawn.
    static let rowGap: CGFloat = Theme.Space.nudge
    /// The line of honey where a drop would land, and the ring round a row it would go into.
    static let dropLine: CGFloat = 2
    /// The cell resting on that line.
    static let dropCell: CGFloat = Theme.Size.caption - 4
    static let variableNameColumn: CGFloat = 220
    static let settingsWidth: CGFloat = 460
    /// The measure of the text that says the data is locked.
    static let lockedTextWidth: CGFloat = 420
    static let pageMaxWidth: CGFloat = 860
    /// Stacked under the request, the response leaves the request this share of the height below the
    /// request line (counted as this allowance), and never less than the minimum.
    static let requestLineAllowance: CGFloat = 96
    static let stackedRequestShare: CGFloat = 0.45
    static let stackedRequestMinHeight: CGFloat = 160

    // MARK: Windows and sheets

    static let windowMinSize = CGSize(width: 760, height: 480)
    static let windowDefaultSize = CGSize(width: 1280, height: 800)
    /// The What's New and the update windows.
    static let dialogWindowMinWidth: CGFloat = 440
    static let whatsNewWindowMinHeight: CGFloat = 320
    static let whatsNewWindowDefaultSize = CGSize(width: 560, height: 640)
    static let updateWindowMinHeight: CGFloat = 200
    static let updateWindowDefaultSize = CGSize(width: 520, height: 420)
    /// A sheet: the merge review, an agent's question.
    static let sheetWidth: CGFloat = 540
    /// The parts a merge review lists, before they scroll.
    static let mergePartsMaxHeight: CGFloat = 360
    /// What an agent asks to send, before it scrolls.
    static let agentContentMaxHeight: CGFloat = 220
    static let noticeLifetime: Duration = .seconds(5)
    /// How long opening the data may take before the window says it is opening.
    static let openingDelay: Duration = .milliseconds(400)
}
