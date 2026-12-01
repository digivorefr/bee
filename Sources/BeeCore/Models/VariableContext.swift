import Foundation

public enum VariableScopeKind: String, Sendable, Codable, CaseIterable {
    /// Set by a script for the current run only.
    case local
    case environment
    case collection
    case global
}

public struct VariableLookup: Hashable, Sendable {
    public var value: String
    public var scope: VariableScopeKind
    public var isSecret: Bool

    public init(value: String, scope: VariableScopeKind, isSecret: Bool) {
        self.value = value
        self.scope = scope
        self.isSecret = isSecret
    }
}

/// The variables visible to one request. Precedence: local, environment, collection, global.
public struct VariableContext: Sendable {
    public var locals: [String: String]
    public var environment: [Variable]
    public var collection: [Variable]
    public var globals: [Variable]

    public init(
        locals: [String: String] = [:], environment: [Variable] = [],
        collection: [Variable] = [], globals: [Variable] = []
    ) {
        self.locals = locals
        self.environment = environment
        self.collection = collection
        self.globals = globals
    }

    public func lookup(_ name: String) -> VariableLookup? {
        if let value = locals[name] {
            return VariableLookup(value: value, scope: .local, isSecret: false)
        }
        let scopes: [(VariableScopeKind, [Variable])] = [
            (.environment, environment), (.collection, collection), (.global, globals),
        ]
        for (kind, variables) in scopes {
            // The last enabled definition of a name wins inside a scope.
            if let match = variables.last(where: { $0.isEnabled && $0.name == name }) {
                return VariableLookup(value: match.value, scope: kind, isSecret: match.isSecret)
            }
        }
        return nil
    }

    /// Every distinct visible name, sorted, for completion.
    public var names: [String] {
        var all = Set(locals.keys)
        for variable in environment + collection + globals where variable.isEnabled && !variable.name.isEmpty {
            all.insert(variable.name)
        }
        return all.sorted()
    }
}

/// A change a script made to a variable, to apply to the live workspace after the run.
public struct VariableChange: Hashable, Sendable {
    public var scope: VariableScopeKind
    public var name: String
    /// `nil` removes the variable.
    public var value: String?
    public var isSecret: Bool

    public init(scope: VariableScopeKind, name: String, value: String?, isSecret: Bool = false) {
        self.scope = scope
        self.name = name
        self.value = value
        self.isSecret = isSecret
    }
}

// MARK: - Applying script changes to the live workspace

public extension Workspace {
    /// Applies what scripts changed. Environment changes go to the active environment, collection
    /// changes to the given collection; a change whose target is missing is ignored.
    mutating func apply(_ changes: [VariableChange], collectionID: UUID?) {
        apply(changes, collectionID: collectionID, environmentID: activeEnvironmentID)
    }

    /// The same, for a request sent with an environment that is not, or is no longer, the active one:
    /// what its scripts changed in the environment goes to the one they ran with.
    mutating func apply(_ changes: [VariableChange], collectionID: UUID?, environmentID: UUID?) {
        for change in changes {
            switch change.scope {
            case .local:
                continue
            case .global:
                Self.apply(change, to: &globals)
            case .environment:
                guard let index = environments.firstIndex(where: { $0.id == environmentID }) else { continue }
                Self.apply(change, to: &environments[index].variables)
            case .collection:
                guard let index = collections.firstIndex(where: { $0.id == collectionID }) else { continue }
                Self.apply(change, to: &collections[index].variables)
            }
        }
    }

    private static func apply(_ change: VariableChange, to variables: inout [Variable]) {
        guard let value = change.value else {
            // Scripts see the enabled variables only: one kept turned off is not theirs to remove.
            variables.removeAll { $0.name == change.name && $0.isEnabled }
            return
        }
        if let index = variables.lastIndex(where: { $0.name == change.name && $0.isEnabled }) {
            variables[index].value = value
            // A script may make a variable secret, never the reverse.
            if change.isSecret { variables[index].isSecret = true }
        } else {
            variables.append(Variable(name: change.name, value: value, isSecret: change.isSecret))
        }
    }
}
