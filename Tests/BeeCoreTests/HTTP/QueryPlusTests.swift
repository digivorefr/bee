import Foundation
import Testing
@testable import BeeCore

/// A `+` written in the query is a space, as in Postman, curl and a browser; one a value brings is a plus.
@Suite struct QueryPlusTests {
    private func sent(_ item: RequestItem, secrets: [String: String] = [:], vars: [String: String] = [:]) throws -> String {
        let context = VariableContext(environment: vars.map { Variable(name: $0.key, value: $0.value) }
            + secrets.map { Variable(name: $0.key, value: $0.value, isSecret: true) })
        return try RequestBuilder.build(item: item, auth: AuthConfig(kind: .none), context: context, settings: AppSettings())
            .request.url.absoluteString
    }

    @Test func aPlusInAPastedAddressIsSentAsASpace() throws {
        let (base, params) = URLTemplate.split("https://x.test/search?q=hello+world&n=1")
        #expect(try sent(RequestItem(url: base, queryParams: params)) == "https://x.test/search?q=hello%20world&n=1")
    }

    @Test func aPlusInAnImportedCurlCommandIsSentAsASpace() throws {
        let address = try CurlCodec.parse("curl 'https://x.test/search?q=a+b'")
        #expect(try sent(address) == "https://x.test/search?q=a%20b")
        let data = try CurlCodec.parse("curl -G -d 'q=a+b' https://x.test/search")
        #expect(try sent(data) == "https://x.test/search?q=a%20b")
    }

    @Test func aPlusAVariableOrASecretBringsStaysAPlus() throws {
        let item = RequestItem(url: "https://x.test/p", queryParams: [
            KeyValue(key: "phone", value: "{{phone}}"),
            KeyValue(key: "key", value: "ab+cd", isSecret: true),
            KeyValue(key: "mixed", value: "+{{phone}}"),
        ])
        #expect(try sent(item, vars: ["phone": "+33"]) == "https://x.test/p?phone=%2B33&key=ab%2Bcd&mixed=%20%2B33")
    }

    @Test func theCurlCommandSendsWhatBeeSends() {
        let item = RequestItem(url: "https://x.test/p", queryParams: [
            KeyValue(key: "q", value: "a+b"), KeyValue(key: "v", value: "{{v}}"),
        ])
        #expect(CurlCodec.command(for: item, auth: AuthConfig(kind: .none)).contains("https://x.test/p?q=a%20b&v={{v}}"))
    }

    @Test func anAuthorizationHeaderWinsOverTheCredentialsOfDashU() throws {
        let item = try CurlCodec.parse("curl -u a:b -H 'Authorization: Bearer xyz' https://x.test")
        #expect(item.auth.kind == .bearer)
        #expect(item.auth.bearerToken.value == "xyz")
        let custom = try CurlCodec.parse("curl -u a:b -H 'Authorization: Digest abc' https://x.test")
        #expect(custom.auth.kind == AuthKind.none)
        #expect(custom.headers.contains { $0.key == "Authorization" && $0.value == "Digest abc" && $0.isSecret })
        let alone = try CurlCodec.parse("curl -u a:b https://x.test")
        #expect(alone.auth.kind == .basic)
    }

    @Test func anAPIKeyInTheQueryIsWrittenOnceInTheCurlCommand() {
        let item = RequestItem(url: "https://x.test/p", queryParams: [KeyValue(key: "api_key", value: "{{k}}")])
        let auth = AuthConfig(kind: .apiKey, apiKeyName: "api_key", apiKeyValue: SecretField(value: "{{k}}"), apiKeyLocation: .query)
        let command = CurlCodec.command(for: item, auth: auth)
        #expect(command.components(separatedBy: "api_key=").count == 2)
    }
}
