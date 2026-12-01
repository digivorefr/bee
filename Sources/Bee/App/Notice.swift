import Foundation

/// A short message shown at the bottom of the window. Information passes after a few seconds; an error, or a
/// notice that offers something to do, stays until it is dismissed.
struct Notice: Identifiable, Equatable {
    enum Kind { case info, error }

    enum Action { case showUpdate }

    let id = UUID()
    var kind: Kind
    var message: String
    var action: Action?

    /// Information that goes away by itself.
    var isPassing: Bool { kind == .info && action == nil }
}

extension AppModel {
    func report(_ error: any Error) {
        fail(error.localizedDescription)
    }

    /// An error in Bee's own words: what happened, and what to do.
    func fail(_ message: String) {
        post(Notice(kind: .error, message: message))
    }

    func inform(_ message: String) {
        post(Notice(kind: .info, message: message))
    }
}
