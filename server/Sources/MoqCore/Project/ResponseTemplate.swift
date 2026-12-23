import Foundation

/// Variable references in response bodies and header values.
///
/// A reference is exactly `{{name}}`: two opening braces, a name matching
/// ``ProjectVariables/namePattern``, two closing braces, nothing in between. Everything else is
/// literal text, including `{{ name }}`, `{{#if}}` and a lone `{{`. There is no escape syntax
/// and no recursion: a value that contains `{{other}}` is inserted as written.
///
/// Rendering works on bytes in one pass, so a body is never decoded or parsed. Braces are
/// ASCII and never occur inside a multi-byte UTF-8 sequence, so any UTF-8 text survives as is.
public enum ResponseTemplate {
    /// How a value is written into the bytes around it.
    public enum Escaping: Sendable, Equatable {
        /// The value's UTF-8 bytes as they are.
        case none
        /// The value escaped for the inside of a JSON string: `"`, `\` and control characters
        /// are escaped, everything else, non-ASCII included, is written as UTF-8.
        case jsonString

        /// `.jsonString` for `application/json` and any `+json` type, `.none` otherwise.
        public init(contentType: String?) {
            self = MediaType.isJSON(contentType) ? .jsonString : .none
        }
    }

    /// The names referenced in `data`, each once, in order of first appearance. Declared or not.
    public static func references(in data: Data) -> [String] {
        var seen: Set<String> = []
        return referenceRanges(in: data).compactMap { seen.insert($0.name).inserted ? $0.name : nil }
    }

    public static func references(in text: String) -> [String] {
        references(in: Data(text.utf8))
    }

    /// The names written with spaces or tabs inside the braces, as in `{{ name }}`, each once, in
    /// order of first appearance. That is literal text, not a reference, so this only serves to
    /// point out a likely mistake.
    public static func spacedReferences(in data: Data) -> [String] {
        guard data.range(of: Data([openBrace, openBrace])) != nil else { return [] }
        return data.withUnsafeBytes { bytes in
            var seen: Set<String> = []
            var names: [String] = []
            var index = 0
            while index + 1 < bytes.count {
                guard bytes[index] == openBrace, bytes[index + 1] == openBrace,
                    let found = spacedName(in: bytes, from: index + 2)
                else {
                    index += 1
                    continue
                }
                if seen.insert(found.name).inserted { names.append(found.name) }
                index = found.end
            }
            return names
        }
    }

    public static func spacedReferences(in text: String) -> [String] {
        spacedReferences(in: Data(text.utf8))
    }

    /// `data` with every reference to a name in `variables` replaced by its value. A reference
    /// to any other name stays as written. Returns `data` itself when nothing is replaced.
    public static func render(_ data: Data, with variables: ResolvedVariables, escaping: Escaping) -> Data {
        let references = referenceRanges(in: data)
        guard references.contains(where: { variables.value(of: $0.name) != nil }) else { return data }

        let bytes = [UInt8](data)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var cursor = 0
        for reference in references {
            guard let value = variables.value(of: reference.name) else { continue }
            output.append(contentsOf: bytes[cursor..<reference.range.lowerBound])
            append(value, escaping: escaping, to: &output)
            cursor = reference.range.upperBound
        }
        output.append(contentsOf: bytes[cursor...])
        return Data(output)
    }

    public static func render(_ text: String, with variables: ResolvedVariables, escaping: Escaping) -> String {
        let data = Data(text.utf8)
        let rendered = render(data, with: variables, escaping: escaping)
        return rendered == data ? text : String(decoding: rendered, as: UTF8.self)
    }

    // MARK: - Scanning

    private static let openBrace: UInt8 = 0x7B
    private static let closeBrace: UInt8 = 0x7D

    /// Every reference in `data` with its byte range, offsets from the start of `data`.
    private static func referenceRanges(in data: Data) -> [(range: Range<Int>, name: String)] {
        guard data.range(of: Data([openBrace, openBrace])) != nil else { return [] }
        return data.withUnsafeBytes { bytes in
            var found: [(range: Range<Int>, name: String)] = []
            var index = 0
            while index + 1 < bytes.count {
                guard bytes[index] == openBrace, bytes[index + 1] == openBrace,
                    let end = referenceEnd(in: bytes, nameStart: index + 2)
                else {
                    index += 1
                    continue
                }
                let nameBytes = UnsafeRawBufferPointer(rebasing: bytes[(index + 2)..<(end - 2)])
                let name = String(decoding: nameBytes, as: UTF8.self)
                found.append((index..<end, name))
                index = end
            }
            return found
        }
    }

    /// The offset just past the closing braces when a valid name followed by `}}` starts at
    /// `nameStart`, nil otherwise.
    private static func referenceEnd(in bytes: UnsafeRawBufferPointer, nameStart: Int) -> Int? {
        guard nameStart < bytes.count, ProjectVariables.isNameStart(bytes[nameStart]) else { return nil }
        var cursor = nameStart + 1
        while cursor < bytes.count, ProjectVariables.isNameContinuation(bytes[cursor]) {
            cursor += 1
        }
        guard cursor + 1 < bytes.count, bytes[cursor] == closeBrace, bytes[cursor + 1] == closeBrace else {
            return nil
        }
        return cursor + 2
    }

    /// The name between the braces that open just before `start`, and the offset past the closing
    /// ones, when it has a space or tab on at least one side. Nil otherwise.
    private static func spacedName(in bytes: UnsafeRawBufferPointer, from start: Int) -> (name: String, end: Int)? {
        func skipBlanks(_ offset: Int) -> Int {
            var cursor = offset
            while cursor < bytes.count, bytes[cursor] == 0x20 || bytes[cursor] == 0x09 { cursor += 1 }
            return cursor
        }
        let nameStart = skipBlanks(start)
        guard nameStart < bytes.count, ProjectVariables.isNameStart(bytes[nameStart]) else { return nil }
        var nameEnd = nameStart + 1
        while nameEnd < bytes.count, ProjectVariables.isNameContinuation(bytes[nameEnd]) { nameEnd += 1 }
        let close = skipBlanks(nameEnd)
        guard close + 1 < bytes.count, bytes[close] == closeBrace, bytes[close + 1] == closeBrace,
            nameStart > start || close > nameEnd
        else { return nil }
        let name = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[nameStart..<nameEnd]), as: UTF8.self)
        return (name, close + 2)
    }

    // MARK: - Escaping

    private static func append(_ value: String, escaping: Escaping, to output: inout [UInt8]) {
        switch escaping {
        case .none:
            output.append(contentsOf: value.utf8)
        case .jsonString:
            for byte in value.utf8 {
                switch byte {
                case 0x22: output.append(contentsOf: [0x5C, 0x22])
                case 0x5C: output.append(contentsOf: [0x5C, 0x5C])
                case 0x08: output.append(contentsOf: [0x5C, 0x62])
                case 0x0C: output.append(contentsOf: [0x5C, 0x66])
                case 0x0A: output.append(contentsOf: [0x5C, 0x6E])
                case 0x0D: output.append(contentsOf: [0x5C, 0x72])
                case 0x09: output.append(contentsOf: [0x5C, 0x74])
                case 0x00...0x1F: output.append(contentsOf: unicodeEscape(byte))
                default: output.append(byte)
                }
            }
        }
    }

    /// `\u00XX` for a control byte.
    private static func unicodeEscape(_ byte: UInt8) -> [UInt8] {
        let hexDigits = Array("0123456789abcdef".utf8)
        return [0x5C, 0x75, 0x30, 0x30, hexDigits[Int(byte >> 4)], hexDigits[Int(byte & 0x0F)]]
    }
}
