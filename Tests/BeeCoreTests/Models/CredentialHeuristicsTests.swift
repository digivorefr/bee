import Testing
@testable import BeeCore

@Suite struct CredentialHeuristicsTests {
    @Test(arguments: [
        "jwt", "userJwt", "csrf_token", "session_sid", "otp", "X-Sig", "db_pass", "apiKey", "x-api-key", "secret_key",
        "AccessKey", "accesskey", "X-Auth", "basicAuth", "authToken", "Authorization", "oauth_state", "Cookie",
    ])
    func aNameThatHoldsACredentialLooksSensitive(_ name: String) {
        #expect(CredentialHeuristics.looksSensitive(name: name))
    }

    @Test(arguments: [
        "baseUrl", "sidebar", "design", "passenger", "userName", "considered", "hotpath",
        "monkey", "hockey", "turkey", "author", "authorName", "authority", "keyboard",
    ])
    func aNameThatOnlyContainsACredentialWordDoesNot(_ name: String) {
        #expect(!CredentialHeuristics.looksSensitive(name: name))
    }
}
