import Testing
@testable import BeeCore

@Suite struct AddressPartsTests {
    private func parts(_ address: String) -> [String] {
        let parts = AddressParts(address)
        return [String(parts.scheme), String(parts.authority), String(parts.rest)]
    }

    @Test func anAddressIsCutIntoSchemeAuthorityAndRest() {
        #expect(parts("https://user:pw@api.x.test:8443/a?b=c#d") == ["https://", "user:pw@api.x.test:8443", "/a?b=c#d"])
        #expect(parts("{{proto}}://{{host}}/a") == ["{{proto}}://", "{{host}}", "/a"])
        #expect(parts("http://[::1]:8080") == ["http://", "[::1]:8080", ""])
    }

    @Test func withoutASchemeTheAuthorityComesFirst() {
        #expect(parts("localhost:8080/a") == ["", "localhost:8080", "/a"])
        #expect(parts("{{baseUrl}}/items") == ["", "{{baseUrl}}", "/items"])
        #expect(parts("") == ["", "", ""])
    }

    @Test func aSchemeFurtherOnIsPartOfThePathOrTheQuery() {
        #expect(parts("{{base}}/go?next=https://evil.test") == ["", "{{base}}", "/go?next=https://evil.test"])
        #expect(AgentReader.origin(of: "{{base}}/go?next=https://evil.test") == "{{base}}")
    }

    @Test func theUserIsToldFromTheHost() {
        let parts = AddressParts("https://a:b@c@host.test/p")
        #expect(parts.userInfo == "a:b@c")
        #expect(parts.hostAndPort == "host.test")
        #expect(AddressParts("https://host.test").userInfo == nil)
    }
}
