import Foundation
import MoqCore

/// A request body recorded in history by `serve --capture-request-bodies <bytes>`, cut to that
/// many bytes.
///
/// Credentials are replaced with `[redacted]` before the body is stored, and ``redactions`` lists
/// each with a fingerprint a test can compare against:
/// - In a JSON body, every string or number below a member whose name ``CredentialNames`` lists,
///   and every string that holds a JWT under a name that is not exempt. Objects and arrays keep
///   their structure, so a credential object keeps its member names; `null` and booleans are kept.
/// - In any other UTF-8 text, in turn: credential fields of a form-urlencoded body (or text shaped
///   like one) and of a multipart form, the whole value of `"name": value` pairs under a credential
///   name (malformed JSON, JSON lines), and every JWT. Other formats (XML, YAML, single-quoted keys)
///   are scrubbed of JWTs only.
///
/// A body with nothing to redact is stored byte for byte; otherwise the redacted text is stored.
/// JSON this server cannot read (see ``JSONParseError/exceedsLimits``) cannot be redacted by name, so
/// it is not stored at all: ``withheld`` says why. Binary bodies are stored as sent, base64-encoded.
public struct CapturedBody: Codable, Sendable, Equatable {
    public enum Encoding: String, Codable, Sendable {
        case utf8
        case base64
    }

    /// The text stored in place of a redacted value.
    public static let redactedPlaceholder = "[redacted]"
    /// The most credentials one body may hold; a body with more is withheld.
    public static let maximumRedactions = 256
    /// The longest media type recorded.
    static let maximumContentTypeLength = 100

    /// The captured bytes: text for UTF-8 bodies, base64 otherwise. Empty when ``withheld``.
    public let value: String
    public let encoding: Encoding
    /// The full body size in bytes as sent, before redaction and truncation.
    public let size: Int
    public let truncated: Bool
    /// The request's media type, lowercased and without parameters, e.g. `application/json`.
    public var contentType: String?
    /// What was redacted, in body order; `nil` when nothing was.
    public var redactions: [BodyRedaction]?
    /// The size in bytes of the redacted text, when redaction changed the body. Truncation applies to
    /// this text, so it is what `--capture-request-bodies` must allow to keep the whole body.
    public var redactedSize: Int?
    /// Why the body was not stored, e.g. `JSON this server cannot read: nesting deeper than 64 levels`.
    public var withheld: String?

    public init(
        value: String, encoding: Encoding, size: Int, truncated: Bool, contentType: String? = nil,
        redactions: [BodyRedaction]? = nil, redactedSize: Int? = nil, withheld: String? = nil
    ) {
        self.value = value
        self.encoding = encoding
        self.size = size
        self.truncated = truncated
        self.contentType = contentType
        self.redactions = redactions
        self.redactedSize = redactedSize
        self.withheld = withheld
    }

    /// Captures at most `limit` bytes of `data`, after redacting credentials. A cut inside a UTF-8
    /// sequence backs off to the previous character boundary so text stays text; non-UTF-8 bodies
    /// are base64-encoded.
    ///
    /// - Parameter contentType: the request's `Content-Type` header, if any.
    public static func capture(
        _ data: Data, limit: Int, contentType: String? = nil, credentialNames: CredentialNames = .builtIn
    ) -> CapturedBody {
        let mediaType = normalizedMediaType(contentType)
        guard let text = String(data: data, encoding: .utf8) else {
            var body = truncate(data, size: data.count, limit: limit)
            body.contentType = mediaType
            return body
        }
        var stored = data
        var redactions: [BodyRedaction] = []
        do {
            let parsed = try JSONValue.parseReportingDuplicates(data)
            let result = redactJSON(parsed.value, credentialNames: credentialNames)
            if !result.redactions.isEmpty || parsed.hadDuplicateNames {
                stored = Data(result.value.jsonText.utf8)
                redactions = result.redactions
            }
        } catch let error as JSONParseError where error.exceedsLimits {
            return withheldBody(
                "JSON this server cannot read: \(error.message)", size: data.count, contentType: mediaType)
        } catch {
            let result = redactText(text, contentType: contentType, credentialNames: credentialNames)
            if !result.redactions.isEmpty {
                stored = Data(result.text.utf8)
                redactions = result.redactions
            }
        }
        guard redactions.count <= maximumRedactions else {
            return withheldBody(
                "more than \(maximumRedactions) credentials to redact", size: data.count, contentType: mediaType)
        }
        var body = truncate(stored, size: data.count, limit: limit)
        body.contentType = mediaType
        body.redactions = redactions.isEmpty ? nil : redactions
        body.redactedSize = stored == data ? nil : stored.count
        return body
    }

    private static func withheldBody(_ reason: String, size: Int, contentType: String?) -> CapturedBody {
        CapturedBody(
            value: "", encoding: .utf8, size: size, truncated: false, contentType: contentType, withheld: reason)
    }

    /// `type/subtype`, lowercased, without parameters, at most 100 characters; `nil` when empty.
    static func normalizedMediaType(_ header: String?) -> String? {
        guard let header else { return nil }
        let mediaType = header.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let mediaType, !mediaType.isEmpty else { return nil }
        return String(mediaType.prefix(maximumContentTypeLength))
    }

    private static func truncate(_ data: Data, size: Int, limit: Int) -> CapturedBody {
        let truncated = data.count > limit
        var prefix = data.prefix(limit)
        if let text = String(data: prefix, encoding: .utf8) {
            return CapturedBody(value: text, encoding: .utf8, size: size, truncated: truncated)
        }
        if truncated {
            for _ in 0..<3 where !prefix.isEmpty {
                prefix = prefix.dropLast()
                if let text = String(data: prefix, encoding: .utf8) {
                    return CapturedBody(value: text, encoding: .utf8, size: size, truncated: true)
                }
            }
        }
        return CapturedBody(
            value: data.prefix(limit).base64EncodedString(), encoding: .base64, size: size, truncated: truncated)
    }

    // MARK: - JSON

    static func redactJSON(
        _ document: JSONValue, credentialNames: CredentialNames
    ) -> (value: JSONValue, redactions: [BodyRedaction]) {
        let result = document.redacting(with: .string(redactedPlaceholder)) { node in
            isCredential(node, credentialNames: credentialNames)
        }
        let redactions = result.redacted.map { node in
            BodyRedaction(path: node.normalizedPath, fingerprint: fingerprint(of: node.value))
        }
        return (result.value, redactions)
    }

    /// Whether a JSON node is a credential value: a string or number below a member whose name is
    /// listed, or a string holding a JWT whose nearest member name is not exempt. Objects and arrays
    /// never are, so redaction keeps their structure; `null` and booleans carry no secret.
    static func isCredential(_ node: JSONPathNode, credentialNames: CredentialNames) -> Bool {
        switch node.value {
        case .string, .number: break
        default: return false
        }
        let names = node.memberNames
        if names.contains(where: credentialNames.isCredentialBodyField) { return true }
        guard case .string(let text) = node.value, text.contains(".eyJ") else { return false }
        return credentialNames.isCredentialBodyField(names.last, value: text)
    }

    /// The fingerprint a redacted value is recorded with: of the string itself, or of a number's
    /// JSON spelling.
    static func fingerprint(of value: JSONValue) -> String {
        if case .string(let text) = value { return CapturedHeader.fingerprint(of: text) }
        return CapturedHeader.fingerprint(of: value.jsonText)
    }

    // MARK: - Text

    /// Redacts a UTF-8 body that is not JSON. Each scrubber runs in turn: form fields when the body is
    /// a declared or form-shaped form, multipart fields by name, `"name": value` pairs under a
    /// credential name (malformed JSON, JSON lines), and finally every JWT.
    static func redactText(
        _ text: String, contentType: String?, credentialNames: CredentialNames
    ) -> (text: String, redactions: [BodyRedaction]) {
        let mediaType = normalizedMediaType(contentType)
        var result = (text: text, redactions: [BodyRedaction]())
        if mediaType == "application/x-www-form-urlencoded" || looksLikeForm(text) {
            result = redactForm(result.text, credentialNames: credentialNames)
        }
        if mediaType?.hasPrefix("multipart/") == true,
            let boundary = multipartBoundary(contentType) ?? leadingBoundary(text)
        {
            result = merge(result, redactMultipart(result.text, boundary: boundary, credentialNames: credentialNames))
        }
        result = merge(result, redactQuotedPairs(result.text, credentialNames: credentialNames))
        return merge(result, redactJWTs(in: result.text))
    }

    private static func merge(
        _ earlier: (text: String, redactions: [BodyRedaction]), _ later: (text: String, redactions: [BodyRedaction])
    ) -> (text: String, redactions: [BodyRedaction]) {
        (later.text, earlier.redactions + later.redactions)
    }

    /// `a=1&b=2`: no whitespace, and every `&`-separated part has an `=`.
    private static func looksLikeForm(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return false }
        return text.split(separator: "&").allSatisfy { $0.contains("=") }
    }

    static func redactForm(
        _ text: String, credentialNames: CredentialNames
    ) -> (text: String, redactions: [BodyRedaction]) {
        var redactions: [BodyRedaction] = []
        let pairs = text.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = formDecode(parts[0])
            let value = parts.count == 2 ? formDecode(parts[1]) : ""
            let credential =
                name.isEmpty
                ? CredentialNames.containsJWT(value)
                : credentialNames.isCredentialQueryParameter(name, value: value)
            guard credential else { return String(pair) }
            redactions.append(
                BodyRedaction(name: name.isEmpty ? nil : name, fingerprint: CapturedHeader.fingerprint(of: value)))
            return "\(parts[0])=\(redactedPlaceholder)"
        }
        return (pairs.joined(separator: "&"), redactions)
    }

    private static func formDecode(_ component: Substring) -> String {
        let formEncoded = String(component).replacingOccurrences(of: "+", with: " ")
        return formEncoded.removingPercentEncoding ?? formEncoded
    }

    // MARK: Multipart

    /// The `boundary` parameter of a `multipart/form-data` Content-Type header.
    static func multipartBoundary(_ header: String?) -> String? {
        guard let header else { return nil }
        for parameter in header.split(separator: ";").dropFirst() {
            let parts = parameter.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "boundary" else {
                continue
            }
            let value = parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(
                in: CharacterSet(charactersIn: "\""))
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// The boundary a multipart body starts with (`--boundary` on its first line), for a request that
    /// did not declare one.
    static func leadingBoundary(_ text: String) -> String? {
        guard text.hasPrefix("--"), let line = text.split(whereSeparator: \.isNewline).first else { return nil }
        let boundary = String(line.dropFirst(2))
        return boundary.isEmpty ? nil : boundary
    }

    /// Replaces the whole value of every multipart part whose name is a credential, file parts
    /// included.
    static func redactMultipart(
        _ text: String, boundary: String, credentialNames: CredentialNames
    ) -> (text: String, redactions: [BodyRedaction]) {
        let delimiter = "--" + boundary
        var parts = text.components(separatedBy: delimiter)
        var redactions: [BodyRedaction] = []
        for index in parts.indices.dropFirst() {
            let part = parts[index]
            guard !part.hasPrefix("--"),
                let split = part.range(of: "\r\n\r\n") ?? part.range(of: "\n\n")
            else { continue }
            let headers = part[..<split.lowerBound]
            guard let name = dispositionParameter("name", in: headers), credentialNames.isCredentialBodyField(name)
            else { continue }
            var value = String(part[split.upperBound...])
            var ending = ""
            for suffix in ["\r\n", "\n"] where value.hasSuffix(suffix) {
                value.removeLast(suffix.count)
                ending = suffix
                break
            }
            redactions.append(BodyRedaction(name: name, fingerprint: CapturedHeader.fingerprint(of: value)))
            parts[index] = String(part[..<split.upperBound]) + redactedPlaceholder + ending
        }
        return (parts.joined(separator: delimiter), redactions)
    }

    /// A `Content-Disposition` parameter such as `name="password"`, quoted or not. `name` does not
    /// match inside `filename`.
    private static func dispositionParameter(_ parameter: String, in headers: Substring) -> String? {
        for line in headers.split(whereSeparator: \.isNewline)
        where line.lowercased().hasPrefix("content-disposition:") {
            for field in line.split(separator: ";").dropFirst() {
                let parts = field.split(separator: "=", maxSplits: 1)
                guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == parameter else {
                    continue
                }
                return parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(
                    in: CharacterSet(charactersIn: "\""))
            }
        }
        return nil
    }

    // MARK: Name-value pairs

    private static let quote = UInt8(ascii: "\"")
    private static let backslash = UInt8(ascii: "\\")

    /// Replaces the value of every `"name": value` pair whose name is a credential with
    /// `"[redacted]"`: a string, a number or word, or a whole object or array. Every quote is tried as
    /// the start of a name, so a stray quote earlier in the text cannot hide a pair; the text between
    /// two quotes is still read only once or twice, so a long body costs linear time.
    static func redactQuotedPairs(
        _ text: String, credentialNames: CredentialNames
    ) -> (text: String, redactions: [BodyRedaction]) {
        let bytes = Array(text.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var redactions: [BodyRedaction] = []
        var index = 0
        while index < bytes.count {
            guard bytes[index] == quote else {
                output.append(bytes[index])
                index += 1
                continue
            }
            let literalEnd = stringEnd(bytes, from: index)
            let literal = bytes[index..<literalEnd]
            var cursor = skipSpace(bytes, from: literalEnd)
            guard cursor < bytes.count, bytes[cursor] == UInt8(ascii: ":"), literal.count <= 512,
                case .string(let name)? = try? JSONValue.parse(Data(literal)),
                credentialNames.isCredentialBodyField(name)
            else {
                output.append(bytes[index])
                index += 1
                continue
            }
            output.append(contentsOf: literal)
            index = literalEnd
            cursor = skipSpace(bytes, from: cursor + 1)
            let valueEnd = valueEnd(bytes, from: cursor)
            guard valueEnd > cursor else { continue }
            output.append(contentsOf: bytes[index..<cursor])
            let raw = bytes[cursor..<valueEnd]
            let value: String
            if case .string(let decoded)? = try? JSONValue.parse(Data(raw)) {
                value = decoded
            } else {
                value = String(decoding: raw, as: UTF8.self)
            }
            redactions.append(BodyRedaction(name: name, fingerprint: CapturedHeader.fingerprint(of: value)))
            output.append(contentsOf: Array("\"\(redactedPlaceholder)\"".utf8))
            index = valueEnd
        }
        return (String(decoding: output, as: UTF8.self), redactions)
    }

    /// The index after the string literal that starts at `start`, or the end of `bytes` when it is
    /// not closed.
    private static func stringEnd(_ bytes: [UInt8], from start: Int) -> Int {
        var index = start + 1
        while index < bytes.count {
            if bytes[index] == backslash {
                index += 2
                continue
            }
            if bytes[index] == quote { return index + 1 }
            index += 1
        }
        return bytes.count
    }

    private static func skipSpace(_ bytes: [UInt8], from start: Int) -> Int {
        var index = start
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        return index
    }

    /// The index after the value that starts at `start`: a string, a balanced object or array, or
    /// anything else up to a delimiter or line end.
    private static func valueEnd(_ bytes: [UInt8], from start: Int) -> Int {
        guard start < bytes.count else { return start }
        switch bytes[start] {
        case quote:
            return stringEnd(bytes, from: start)
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            var depth = 0
            var index = start
            while index < bytes.count {
                switch bytes[index] {
                case quote:
                    index = stringEnd(bytes, from: index)
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    depth -= 1
                    if depth == 0 { return index + 1 }
                default:
                    break
                }
                index += 1
            }
            return bytes.count
        default:
            var index = start
            let stops: Set<UInt8> = [
                UInt8(ascii: ","), UInt8(ascii: "}"), UInt8(ascii: "]"), 0x0A, 0x0D,
            ]
            while index < bytes.count, !stops.contains(bytes[index]) { index += 1 }
            while index > start, [0x20, 0x09].contains(bytes[index - 1]) { index -= 1 }
            return index
        }
    }

    // MARK: JWTs

    private static func redactJWTs(in text: String) -> (text: String, redactions: [BodyRedaction]) {
        let ranges = CredentialNames.jwtRanges(in: text)
        guard !ranges.isEmpty else { return (text, []) }
        var output = ""
        var cursor = text.startIndex
        for range in ranges {
            output += text[cursor..<range.lowerBound]
            output += redactedPlaceholder
            cursor = range.upperBound
        }
        output += text[cursor...]
        return (output, ranges.map { BodyRedaction(fingerprint: CapturedHeader.fingerprint(of: String(text[$0]))) })
    }
}

/// One credential ``CapturedBody`` replaced: where it was and the fingerprint of what was sent.
public struct BodyRedaction: Codable, Sendable, Equatable {
    /// For a JSON body, the RFC 9535 normalized path of the redacted value, e.g. `$['user']['password']`.
    public let path: String?
    /// For a body that is not JSON, the field name the credential was found under; `nil` for a JWT
    /// found by its shape.
    public let name: String?
    /// First 16 hex characters of the SHA-256 of the value; see ``CapturedHeader/fingerprint(of:)``.
    /// A JSON number is fingerprinted as its JSON spelling.
    public let fingerprint: String

    public init(path: String? = nil, name: String? = nil, fingerprint: String) {
        self.path = path
        self.name = name
        self.fingerprint = fingerprint
    }
}
