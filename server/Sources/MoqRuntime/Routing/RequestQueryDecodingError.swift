import Foundation
import MoqCore

extension RequestQuery {
    /// Why `error` refused a request query, naming the field in the style of the body-operand messages.
    /// The message is built from the field's location only and never from the value sent, which may be
    /// a credential. `json` is the query as sent.
    static func decodingProblem(_ error: any Error, in json: JSONValue) -> String {
        let fallback = "Invalid request query"
        guard let error = error as? DecodingError else { return fallback }
        switch error {
        case .keyNotFound(let key, let context):
            let owner = location(context.codingPath)
            return owner.isEmpty
                ? "\(key.stringValue) is required" : "\(owner): \(key.stringValue) is required"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            // A number the decoder cannot represent arrives without its location.
            if context.codingPath.isEmpty { return numberProblem(in: json).map { "\(fallback): \($0)" } ?? fallback }
            guard let expected = expectation(at: context.codingPath) else { return fallback }
            return "\(location(context.codingPath)) must be \(expected)"
        @unknown default:
            return fallback
        }
    }

    /// Which top-level number of `json` the decoder could not represent.
    private static func numberProblem(in json: JSONValue) -> String? {
        guard case .object(let object) = json else { return nil }
        if case .number(let since)? = object["since"], Double(since.text)?.isFinite != true {
            return "since is out of range"
        }
        if case .number(let number)? = object["times"], let times = Double(number.text) {
            if times.rounded() != times { return "times must be a whole number" }
            if Int(exactly: times) == nil { return "times is out of range" }
        }
        return nil
    }

    /// `headers[0].name` for the path to that field.
    private static func location(_ path: [any CodingKey]) -> String {
        path.reduce(into: "") { text, key in
            // A claim name made of digits also has an `intValue`, and is a name, not an index.
            if let index = key.intValue, text != "claims" {
                text += "[\(index)]"
            } else {
                text += text.isEmpty ? key.stringValue : ".\(key.stringValue)"
            }
        }
    }

    /// What the field at `path` takes. `nil` for the query itself or a field not listed here.
    private static func expectation(at path: [any CodingKey]) -> String? {
        guard let last = path.last else { return nil }
        // The keys under `claims` are the caller's claim names, so they are not looked up as fields.
        if path.count == 2, path.first?.stringValue == "claims" { return "a string" }
        if last.intValue != nil { return "an object" }
        // Body condition fields are checked before decoding, and `equals` there takes any JSON value.
        if path.count > 2, path.first?.stringValue == "body" { return nil }
        switch last.stringValue {
        case "endpoint", "method", "path", "name", "scheme", "fingerprint", "fingerprintOf", "equals":
            return "a string"
        case "present", "rejected", "unmatched", "includeUnattributed": return "true or false"
        case "since": return "a number"
        case "times": return "a whole number"
        case "headers", "query", "body": return "an array"
        case "claims": return "an object of strings"
        case "scope": return "session or sessionless"
        default: return nil
        }
    }
}
