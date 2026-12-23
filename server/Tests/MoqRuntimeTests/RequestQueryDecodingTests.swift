import Foundation
import Testing
import Vapor

@testable import MoqRuntime

struct RequestQueryDecodingTests {
    @Test(
        "A mistyped query is refused naming the field",
        arguments: [
            (#"{"headers":[{"name":1}]}"#, "headers[0].name must be a string"),
            (#"{"query":[{"name":"a","present":"yes"}]}"#, "query[0].present must be true or false"),
            (#"{"headers":[{"equals":"x"}]}"#, "headers[0]: name is required"),
            (#"{"headers":[{"name":"a"},"b"]}"#, "headers[1] must be an object"),
            (#"{"headers":[null]}"#, "headers[0] must be an object"),
            (#"{"headers":{}}"#, "headers must be an array"),
            (#"{"body":"x"}"#, "body must be an array"),
            (#"{"scope":"everything"}"#, "scope must be session or sessionless"),
            (#"{"since":"now"}"#, "since must be a number"),
            (#"{"times":"one"}"#, "times must be a whole number"),
            (#"{"times":1.5}"#, "Invalid request query: times must be a whole number"),
            (#"{"times":1e30}"#, "Invalid request query: times is out of range"),
            (#"{"since":1e999}"#, "Invalid request query: since is out of range"),
            (#"{"since":-1e999,"times":2}"#, "Invalid request query: since is out of range"),
            (#"{"claims":{"0":1}}"#, "claims.0 must be a string"),
            (#"{"body":[{"path":"$.a","equals":1e999}]}"#, "Invalid request query"),
            (#"{"claims":[]}"#, "claims must be an object of strings"),
            (#"{"claims":{"times":1}}"#, "claims.times must be a string"),
            (#"{"claims":{"sub":null}}"#, "claims.sub must be a string"),
        ])
    func refusals(json: String, message: String) {
        #expect(reason(json) == message)
    }

    @Test("A mistyped credential is not echoed")
    func valueNotEchoed() {
        let text = reason(#"{"headers":[{"name":"Authorization","fingerprintOf":918273645}]}"#)
        #expect(text == "headers[0].fingerprintOf must be a string")
    }

    @Test("A null optional field is still accepted")
    func nullOptionals() {
        #expect(reason(#"{"since":null,"headers":[{"name":"a","equals":null}]}"#) == nil)
    }

    private func reason(_ json: String) -> String? {
        do {
            _ = try AdminHandler.decodeQuery(Data(json.utf8))
            return nil
        } catch {
            return (error as? Abort)?.reason
        }
    }
}
