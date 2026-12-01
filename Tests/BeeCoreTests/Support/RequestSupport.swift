import Foundation
@testable import BeeCore

/// Builds `item` against `context`, with the application settings unless others are given.
func build(
    _ item: RequestItem, auth: AuthConfig = AuthConfig(kind: .none), context: VariableContext,
    settings: AppSettings = AppSettings()
) throws(RequestBuildError) -> BuildOutput {
    try RequestBuilder.build(item: item, auth: auth, context: context, settings: settings)
}

/// Builds `item` with `vars` and `secrets` as plain and secret environment variables.
func build(
    _ item: RequestItem, auth: AuthConfig = AuthConfig(kind: .none), vars: [String: String] = [:],
    secrets: [String: String] = [:], settings: AppSettings = AppSettings()
) throws(RequestBuildError) -> BuildOutput {
    let context = VariableContext(environment: vars.map { Variable(name: $0.key, value: $0.value) }
        + secrets.map { Variable(name: $0.key, value: $0.value, isSecret: true) })
    return try build(item, auth: auth, context: context, settings: settings)
}

extension ResolvedRequest {
    /// The first header with the name, case-insensitively.
    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    var bodyText: String? {
        if case .data(let data) = body { return String(decoding: data, as: UTF8.self) }
        return nil
    }
}
