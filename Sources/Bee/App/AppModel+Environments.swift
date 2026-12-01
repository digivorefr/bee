import BeeCore
import Foundation

extension AppModel {
    // MARK: Variables

    /// The variables visible to a request of the given collection, for placeholders in editors.
    func variableContext(collectionID: UUID?) -> VariableContext {
        variableContext(collectionID: collectionID, environmentID: workspace.activeEnvironmentID)
    }

    /// The variables a request reads when it is sent with the given environment, active or not.
    func variableContext(collectionID: UUID?, environmentID: UUID?) -> VariableContext {
        VariableContext(
            environment: workspace.environments.first { $0.id == environmentID }?.variables ?? [],
            collection: workspace.collections.first { $0.id == collectionID }?.variables ?? [],
            globals: workspace.globals
        )
    }

    // MARK: Environments

    func environment(id: UUID) -> BeeCore.Environment? {
        workspace.environments.first { $0.id == id }
    }

    @discardableResult
    func newEnvironment() -> UUID {
        let environment = BeeCore.Environment()
        mutate { workspace in
            workspace.environments.append(environment)
            if workspace.activeEnvironmentID == nil { workspace.activeEnvironmentID = environment.id }
        }
        selection = .environment(environment.id)
        return environment.id
    }

    func updateEnvironment(_ environment: BeeCore.Environment) {
        mutate { workspace in
            guard let index = workspace.environments.firstIndex(where: { $0.id == environment.id }) else { return }
            var updated = environment
            updated.variables = guardingSecrets(
                in: environment.variables, previous: workspace.environments[index].variables
            )
            workspace.environments[index] = updated
        }
    }

    func renameEnvironment(_ environmentID: UUID, to name: String) {
        guard var environment = workspace.environments.first(where: { $0.id == environmentID }) else { return }
        environment.name = name
        updateEnvironment(environment)
    }

    func duplicateEnvironment(_ environmentID: UUID) {
        guard let source = workspace.environments.first(where: { $0.id == environmentID }) else { return }
        var copy = source
        copy.id = UUID()
        copy.name = source.name + " copy"
        copy.variables = source.variables.map { var variable = $0; variable.id = UUID(); return variable }
        mutate { $0.environments.append(copy) }
        selection = .environment(copy.id)
    }

    func deleteEnvironment(_ environmentID: UUID) {
        mutate { workspace in
            workspace.environments.removeAll { $0.id == environmentID }
            if workspace.activeEnvironmentID == environmentID {
                workspace.activeEnvironmentID = workspace.environments.first?.id
            }
        }
        repairSelection()
    }

    func setActiveEnvironment(_ environmentID: UUID?) {
        mutate { $0.activeEnvironmentID = environmentID }
    }

    func updateGlobals(_ variables: [Variable]) {
        mutate { $0.globals = guardingSecrets(in: variables, previous: $0.globals) }
    }
}
