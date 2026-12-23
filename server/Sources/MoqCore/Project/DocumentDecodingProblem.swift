import Foundation

/// Why a bundle document could not be decoded, in the terms of the document rather than of the
/// Swift types it decodes into.
public enum DocumentDecodingProblem {
    /// A sentence naming the field `error` is about, such as `required key "defaults" is missing.`
    /// An error that is not a `DecodingError` is described as it describes itself.
    public static func describe(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return "\(error)" }
        switch error {
        case .keyNotFound(let key, let context):
            return "required key \"\(location(context.codingPath + [key]))\" is missing."
        case .typeMismatch(let type, let context):
            return "\(subject(context.codingPath)) must be \(expectation(of: type))."
        case .valueNotFound(let type, let context):
            return "\(subject(context.codingPath)) has no value; it must be \(expectation(of: type))."
        case .dataCorrupted(let context):
            let detail = context.underlyingError.map { " \($0)" } ?? ""
            let place = context.codingPath.isEmpty ? "" : "\(subject(context.codingPath)): "
            return "\(place)\(context.debugDescription)\(detail)"
        @unknown default:
            return "\(error)"
        }
    }

    private static func subject(_ path: [any CodingKey]) -> String {
        path.isEmpty ? "the document" : "\"\(location(path))\""
    }

    /// `variants[0].status` for the path to that field.
    private static func location(_ path: [any CodingKey]) -> String {
        path.reduce(into: "") { text, key in
            // A mapping key made of digits also has an `intValue`; only a list position is spelled
            // differently from its number ("Index 0").
            if let index = key.intValue, key.stringValue != String(index) {
                text += "[\(index)]"
            } else {
                text += text.isEmpty ? key.stringValue : ".\(key.stringValue)"
            }
        }
    }

    private static func expectation(of type: any Any.Type) -> String {
        switch type {
        case is String.Type: return "text"
        case is Bool.Type: return "true or false"
        case is any BinaryInteger.Type: return "a whole number"
        case is any BinaryFloatingPoint.Type: return "a number"
        default: break
        }
        // The YAML decoder reports its own node types, which this module does not import.
        switch String(describing: type) {
        case "Mapping": return "a mapping"
        case "Sequence": return "a list"
        case "Scalar": return "a single value"
        case let name: return "a valid \(name)"
        }
    }
}
