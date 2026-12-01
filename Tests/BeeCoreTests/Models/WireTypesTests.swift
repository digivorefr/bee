import Foundation
import Testing
@testable import BeeCore

@Suite struct WireTypesTests {
    @Test func aBodyInAnotherCharsetIsReadByteForByte() {
        let latin1 = HTTPResponse(statusCode: 200, statusText: "OK", body: Data([0x63, 0x61, 0x66, 0xE9]))
        #expect(latin1.text == "café")
        let utf8 = HTTPResponse(statusCode: 200, statusText: "OK", body: Data("café".utf8))
        #expect(utf8.text == "café")
    }

    @Test func headersAreFoundWhateverTheirCase() {
        let headers = [HeaderEntry(name: "content-TYPE", value: "Application/JSON; charset=utf-8"), HeaderEntry(name: "X-A", value: "1")]
        #expect(headers.value(of: "Content-Type") == "Application/JSON; charset=utf-8")
        #expect(headers.mimeType == "application/json")
        #expect(headers.value(of: "x-b") == nil)
        #expect([HeaderEntry]().mimeType == nil)
    }

    @Test func aStatusWithoutItsPhraseGetsTheStandardOne() {
        let response = HTTPResponse(statusCode: 422, statusText: "", body: Data())
        #expect(ScriptResponse(response).status == "Unprocessable Content")
        #expect(ScriptResponse(HTTPResponse(statusCode: 200, statusText: "Fine", body: Data())).status == "Fine")
    }
}
