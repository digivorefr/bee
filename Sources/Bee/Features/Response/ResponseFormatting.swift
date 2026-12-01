import BeeCore
import Foundation

/// How the response page spells durations, sizes and times.
enum ResponseFormat {
    /// Milliseconds below one second, then seconds with two decimals.
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds >= 1 else {
            let milliseconds = max(seconds, 0) * 1000
            if milliseconds > 0, milliseconds < 10 { return String(format: "%.1f ms", milliseconds) }
            return "\(Int(milliseconds.rounded())) ms"
        }
        return String(format: "%.2f s", seconds)
    }

    /// B, KB or MB, in decimal units as the Finder counts them.
    static func size(_ bytes: Int) -> String {
        switch bytes {
        case ..<1000: "\(bytes) B"
        case ..<1_000_000: String(format: "%.1f KB", Double(bytes) / 1000)
        default: String(format: "%.1f MB", Double(bytes) / 1_000_000)
        }
    }

    /// `HH:mm:ss`.
    static func clock(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    /// `Today`, `Yesterday`, then the date.
    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return dayFormatter.string(from: date)
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateFormat = "EEEE, MMMM d, yyyy"
        return formatter
    }()
}

extension AppModel {
    /// The variable a script changed, as the workspace holds it now. A secret is always read from
    /// here when revealed, never from the outcome of the run.
    func currentVariable(for change: VariableChange, environmentName: String?, collectionID: UUID?) -> Variable? {
        let variables: [Variable]
        switch change.scope {
        case .local:
            return nil
        case .environment:
            let active = workspace.activeEnvironment
            let environment = active?.name == environmentName
                ? active
                : workspace.environments.first { $0.name == environmentName } ?? active
            variables = environment?.variables ?? []
        case .collection:
            variables = workspace.collections.first { $0.id == collectionID }?.variables ?? []
        case .global:
            variables = workspace.globals
        }
        return variables.last { $0.isEnabled && $0.name == change.name }
    }
}
