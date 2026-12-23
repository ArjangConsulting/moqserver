import Foundation
import Testing

@testable import MoqCore

@Suite("ResponseTemplate renders exact {{name}} references in one pass over the bytes")
struct ResponseTemplateTests {
    private func variables(_ declared: [String: String]) throws -> ResolvedVariables {
        try ProjectVariables.resolve(declared: declared, overrides: VariableOverrides())
    }

    private func render(
        _ text: String, _ declared: [String: String], escaping: ResponseTemplate.Escaping = .none
    ) throws -> String {
        ResponseTemplate.render(text, with: try variables(declared), escaping: escaping)
    }

    @Test("A repeated reference is replaced everywhere")
    func repeatedReference() throws {
        let rendered = try render("{{host}}/a and {{host}}/b", ["host": "http://api.example.test"])
        #expect(rendered == "http://api.example.test/a and http://api.example.test/b")
    }

    @Test("Adjacent references are each replaced")
    func adjacentReferences() throws {
        let rendered = try render("{{scheme}}{{host}}{{port}}", ["scheme": "https://", "host": "a", "port": ":8443"])
        #expect(rendered == "https://a:8443")
    }

    @Test("A reference to an undeclared name is left as written")
    func undeclaredIsLiteral() throws {
        #expect(try render("{{count}} items at {{host}}", ["host": "h"]) == "{{count}} items at h")
    }

    @Test("Braces that do not form an exact reference stay as they are")
    func nonReferenceBracesUntouched() throws {
        let declared = ["name": "X"]
        #expect(try render("{{ name }}", declared) == "{{ name }}")
        #expect(try render("{{#if name}}", declared) == "{{#if name}}")
        #expect(try render("a lone {{ and }}", declared) == "a lone {{ and }}")
        #expect(try render("{name}", declared) == "{name}")
        #expect(try render("{{name}", declared) == "{{name}")
        #expect(try render("{{9name}}", declared) == "{{9name}}")
        #expect(try render("{{na-me}}", declared) == "{{na-me}}")
        #expect(try render("{{}}", declared) == "{{}}")
        #expect(try render("{{{name}}}", declared) == "{X}")
        #expect(try render("trailing {{", declared) == "trailing {{")
    }

    @Test("A name with spaces or tabs inside the braces is reported apart from the references")
    func spacedReferences() {
        let text = "{{ a }} {{b }} {{ c}} {{\td\t}} {{ a }} {{e}} {{{ f }}}"
        #expect(ResponseTemplate.spacedReferences(in: text) == ["a", "b", "c", "d", "f"])
        #expect(ResponseTemplate.references(in: text) == ["e"])
        for other in ["{{ }}", "{{ #if a }}", "{{ a b }}", "{{ 9a }}", "{{ a }", "{{ a", "{{\na\n}}", "{{ "] {
            #expect(ResponseTemplate.spacedReferences(in: other).isEmpty, "\(other)")
        }
    }

    @Test("Names are case-sensitive")
    func caseSensitive() throws {
        #expect(try render("{{Name}} {{name}}", ["name": "x"]) == "{{Name}} x")
    }

    @Test("A value that contains a reference is inserted as written, not expanded")
    func noRecursion() throws {
        let rendered = try render("{{outer}}", ["outer": "{{inner}}", "inner": "never"])
        #expect(rendered == "{{inner}}")
    }

    @Test("Dollar signs and backslashes in a value are inserted literally")
    func dollarAndBackslash() throws {
        #expect(try render("{{v}}", ["v": #"$1 \1 $0 \\ $"#]) == #"$1 \1 $0 \\ $"#)
    }

    @Test("An empty value removes the reference")
    func emptyValue() throws {
        #expect(try render("a{{v}}b", ["v": ""]) == "ab")
    }

    @Test("JSON escaping escapes quotes, backslashes and control characters and keeps non-ASCII as UTF-8")
    func jsonEscaping() throws {
        let value = "say \"hi\" \\ line\nnext\r\ttab\u{08}\u{0C}\u{01}\u{1F} caf\u{E9} \u{1F600} \u{2028}"
        let rendered = try render(#"{"v":"{{v}}"}"#, ["v": value], escaping: .jsonString)
        #expect(
            rendered
                == #"{"v":"say \"hi\" \\ line\nnext\r\ttab\b\f\u0001\u001f caf"# + "\u{E9} \u{1F600} \u{2028}\"}")

        let parsed = try JSONSerialization.jsonObject(with: Data(rendered.utf8)) as? [String: String]
        #expect(parsed?["v"] == value)
    }

    @Test("Without escaping the value's bytes go in unchanged")
    func rawInsertion() throws {
        #expect(try render("<a>{{v}}</a>", ["v": "\"q\" & caf\u{E9}"]) == "<a>\"q\" & caf\u{E9}</a>")
    }

    @Test("Data with no reference to a declared name comes back unchanged")
    func identicalDataWithoutToken() throws {
        let declared = try variables(["v": "x"])
        let plain = Data("no tokens here".utf8)
        #expect(ResponseTemplate.render(plain, with: declared, escaping: .none) == plain)
        let undeclaredOnly = Data("{{other}}".utf8)
        #expect(ResponseTemplate.render(undeclaredOnly, with: declared, escaping: .jsonString) == undeclaredOnly)
    }

    @Test("Binary bytes around a reference survive rendering")
    func binarySafe() throws {
        let bytes = Data([0xFF, 0x00, 0xFE]) + Data("{{v}}".utf8) + Data([0x80, 0x7B])
        let rendered = ResponseTemplate.render(bytes, with: try variables(["v": "ok"]), escaping: .none)
        #expect(rendered == Data([0xFF, 0x00, 0xFE]) + Data("ok".utf8) + Data([0x80, 0x7B]))
    }

    @Test("A Data slice with a non-zero start index renders correctly")
    func dataSlice() throws {
        let whole = Data("xx{{v}}yy".utf8)
        let slice = whole[2...]
        #expect(ResponseTemplate.render(slice, with: try variables(["v": "1"]), escaping: .none) == Data("1yy".utf8))
        #expect(ResponseTemplate.references(in: slice) == ["v"])
    }

    @Test("references lists each name once, in order of first appearance, declared or not")
    func referencesOrder() {
        let names = ResponseTemplate.references(in: "{{b}} {{a}} {{b}} {{ c }} {{_c1}}")
        #expect(names == ["b", "a", "_c1"])
        #expect(ResponseTemplate.references(in: Data()) == [])
    }

    @Test("Escaping follows the Content-Type")
    func escapingFromContentType() {
        #expect(ResponseTemplate.Escaping(contentType: "application/json") == .jsonString)
        #expect(ResponseTemplate.Escaping(contentType: "application/problem+json; charset=utf-8") == .jsonString)
        #expect(ResponseTemplate.Escaping(contentType: "application/x-ndjson") == .jsonString)
        #expect(ResponseTemplate.Escaping(contentType: "application/jsonl") == .jsonString)
        #expect(ResponseTemplate.Escaping(contentType: "application/yaml") == .none)
        #expect(ResponseTemplate.Escaping(contentType: "text/plain") == .none)
        #expect(ResponseTemplate.Escaping(contentType: nil) == .none)
    }
}

@Suite("MediaType classifies Content-Type values")
struct MediaTypeTests {
    @Test("JSON is application/json, any +json type and line-delimited JSON, ignoring case and parameters")
    func json() {
        #expect(MediaType.isJSON("application/json"))
        #expect(MediaType.isJSON("Application/JSON; charset=utf-8"))
        #expect(MediaType.isJSON("application/vnd.api+json"))
        #expect(MediaType.isJSON("application/x-ndjson"))
        #expect(MediaType.isJSON("application/jsonl"))
        #expect(!MediaType.isJSON("text/plain"))
        #expect(!MediaType.isJSON("application/yaml"))
        #expect(!MediaType.isJSON(nil))
        #expect(!MediaType.isJSON(""))
    }

    @Test("Textual types are text, JSON, XML, YAML, JavaScript, GraphQL, form-urlencoded and M3U8")
    func textual() {
        for type in [
            "text/plain", "text/html; charset=utf-8", "text/event-stream", "application/json",
            "application/hal+json", "application/x-ndjson", "application/jsonl", "application/xml",
            "application/atom+xml", "application/yaml", "application/x-yaml", "application/openapi+yaml",
            "application/javascript", "application/graphql", "application/x-www-form-urlencoded",
            "application/vnd.apple.mpegurl", "audio/mpegurl",
        ] {
            #expect(MediaType.isTextual(type), "\(type)")
        }
        for type in ["image/png", "application/octet-stream", "application/pdf", "application/zip", ""] {
            #expect(!MediaType.isTextual(type), "\(type)")
        }
        #expect(!MediaType.isTextual(nil))
    }

    @Test("essence drops parameters and lowercases")
    func essence() {
        #expect(MediaType.essence(of: " Text/HTML ; charset=UTF-8") == "text/html")
        #expect(MediaType.essence(of: nil) == nil)
        #expect(MediaType.essence(of: "  ") == nil)
    }
}
