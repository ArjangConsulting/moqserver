/// Finds a repeated group whose passes can split the same text in many ways, such as `(a+)+` or
/// `(\w+\s?)*`: a backtracking engine takes time exponential in the subject's length on them.
///
/// A group that may repeat more than once is reported when one of its alternatives has a part that
/// can be backtracked into but nothing that marks where one pass ends. A marker is a required part
/// that the alternative's backtracking parts cannot match, and, if it varies in length itself,
/// another required part that it cannot match: `(\.[a-z]+)*`, `(\d+,)*` and `(\s+\w+)*` have one;
/// `(a+)+`, `(\w+\s?)*` and `(\w\w*)+` do not. Possessive quantifiers (`a++`) and atomic groups
/// (`(?>...)`) are never backtracked into, so they can mark a pass too.
///
/// Character classes are read coarsely: exactly within ASCII, by category beyond it, and letters
/// in either case. The check does not catch every slow pattern: overlapping alternatives such as
/// `(a|aa)+`, or a marker whose neighbours overlap across passes such as `(\s*<[^>]+>\s*)+`, still
/// reach the query's time limit.
enum RegexBacktrackingCheck {
    /// The first ambiguous repeated group in `pattern`, as written with its quantifier, or `nil` if
    /// there is none. `pattern` must already compile.
    static func ambiguousRepeatedGroup(in pattern: String) -> String? {
        var scanner = Scanner(characters: Array(pattern))
        _ = scanner.alternation()
        return scanner.finding
    }
}

/// The characters a part of a pattern can match.
private struct MatchableCharacters {
    var lower: UInt64 = 0
    var upper: UInt64 = 0
    var otherLetters = false
    var otherDigits = false
    var otherSpaces = false
    var otherRest = false

    static let anything = MatchableCharacters(
        lower: .max, upper: .max, otherLetters: true, otherDigits: true, otherSpaces: true, otherRest: true)

    static let digits: MatchableCharacters = {
        var set = ascii { (48...57).contains($0) }
        set.otherDigits = true
        return set
    }()

    static let letters: MatchableCharacters = {
        var set = ascii { (65...90).contains($0) || (97...122).contains($0) }
        set.otherLetters = true
        return set
    }()

    static let word: MatchableCharacters = {
        var set = letters.union(digits)
        set.insertASCII(95)
        return set
    }()

    static let spaces: MatchableCharacters = {
        var set = ascii { [9, 10, 11, 12, 13, 32].contains($0) }
        set.otherSpaces = true
        return set
    }()

    static let punctuation: MatchableCharacters = {
        var set = ascii { (33...47).contains($0) || (58...64).contains($0) || (91...96).contains($0) || $0 >= 123 }
        set.otherRest = true
        return set
    }()

    static func ascii(_ predicate: (UInt8) -> Bool) -> MatchableCharacters {
        var set = MatchableCharacters()
        for code in UInt8(0)...127 where predicate(code) {
            set.insertASCII(code)
        }
        return set
    }

    mutating func insertASCII(_ code: UInt8) {
        if code < 64 {
            lower |= 1 << UInt64(code)
        } else {
            upper |= 1 << UInt64(code - 64)
        }
    }

    /// Adds `character`, and for an ASCII letter its other case too.
    mutating func insert(_ character: Character) {
        guard let code = character.asciiValue else {
            if character.isLetter {
                otherLetters = true
            } else if character.isNumber {
                otherDigits = true
            } else if character.isWhitespace {
                otherSpaces = true
            } else {
                otherRest = true
            }
            return
        }
        insertASCII(code)
        if (65...90).contains(code) {
            insertASCII(code + 32)
        } else if (97...122).contains(code) {
            insertASCII(code - 32)
        }
    }

    mutating func insertRange(from start: Character, to end: Character) {
        guard let first = start.asciiValue, let last = end.asciiValue, first <= last else {
            self = union(.anything)
            return
        }
        for code in first...last {
            insert(Character(Unicode.Scalar(code)))
        }
    }

    func union(_ other: MatchableCharacters) -> MatchableCharacters {
        MatchableCharacters(
            lower: lower | other.lower, upper: upper | other.upper,
            otherLetters: otherLetters || other.otherLetters, otherDigits: otherDigits || other.otherDigits,
            otherSpaces: otherSpaces || other.otherSpaces, otherRest: otherRest || other.otherRest)
    }

    var inverted: MatchableCharacters {
        MatchableCharacters(
            lower: ~lower, upper: ~upper, otherLetters: !otherLetters, otherDigits: !otherDigits,
            otherSpaces: !otherSpaces, otherRest: !otherRest)
    }

    func overlaps(_ other: MatchableCharacters) -> Bool {
        lower & other.lower != 0 || upper & other.upper != 0 || (otherLetters && other.otherLetters)
            || (otherDigits && other.otherDigits) || (otherSpaces && other.otherSpaces)
            || (otherRest && other.otherRest)
    }

    /// The set an escape such as `\w` or `\D` stands for, or `nil` if it is not a class escape.
    static func classEscape(_ letter: Character) -> MatchableCharacters? {
        switch letter {
        case "w": return word
        case "W": return word.inverted
        case "d": return digits
        case "D":
            var set = digits.inverted
            set.otherDigits = true
            return set
        case "s", "h", "v": return spaces
        case "S", "H", "V": return spaces.inverted
        case "R", "X": return anything
        default: return nil
        }
    }

    /// The set a `\p{...}` property stands for; properties not listed here may match anything.
    static func property(_ name: String) -> MatchableCharacters {
        switch name.lowercased().replacingOccurrences(of: "_", with: "") {
        case "l", "letter", "lu", "ll", "lt", "lm", "lo", "alpha", "alphabetic", "uppercase", "lowercase":
            return letters
        case "n", "nd", "number", "digit", "decimalnumber":
            return digits
        case "z", "zs", "space", "whitespace", "separator", "spaceseparator":
            return spaces
        case "p", "punct", "punctuation":
            return punctuation
        default:
            return anything
        }
    }
}

/// One part of an alternative: the characters it can match, whether every pass must match it,
/// and whether its length varies so that the engine can backtrack into it.
private struct Part {
    var characters: MatchableCharacters
    var required: Bool
    var backtracks: Bool
}

private struct Group {
    var alternatives: [[Part]]

    var characters: MatchableCharacters {
        alternatives.joined().reduce(MatchableCharacters()) { $0.union($1.characters) }
    }

    var alwaysMatchesText: Bool { alternatives.allSatisfy { $0.contains(where: \.required) } }
    var backtracks: Bool { alternatives.contains { $0.contains(where: \.backtracks) } }

    var isAmbiguousWhenRepeated: Bool {
        alternatives.contains { parts in parts.contains(where: \.backtracks) && !Self.hasPassMarker(parts) }
    }

    /// Whether some required part shows where a pass ends: no other backtracking part can match its
    /// characters, and if it backtracks itself, another required part cannot either.
    private static func hasPassMarker(_ parts: [Part]) -> Bool {
        parts.indices.contains { index in
            let marker = parts[index]
            guard marker.required else { return false }
            let othersStayClear = parts.indices.allSatisfy { other in
                other == index || !parts[other].backtracks || !parts[other].characters.overlaps(marker.characters)
            }
            guard othersStayClear else { return false }
            if !marker.backtracks { return true }
            return parts.indices.contains { other in
                other != index && parts[other].required && !parts[other].characters.overlaps(marker.characters)
            }
        }
    }
}

private enum Atom {
    case characters(MatchableCharacters)
    case group(Group, atomic: Bool)
    case backreference
}

private struct Quantifier {
    let minimum: Int
    let maximum: Int?
    let possessive: Bool

    var varies: Bool { maximum.map { $0 > minimum } ?? true }
    var repeatsMoreThanOnce: Bool { maximum.map { $0 > 1 } ?? true }
}

private struct Scanner {
    let characters: [Character]
    var index = 0
    var finding: String?
    var freeSpacing = false

    init(characters: [Character]) {
        self.characters = characters
    }

    var current: Character? { index < characters.count ? characters[index] : nil }

    func peek(_ offset: Int) -> Character? {
        index + offset < characters.count ? characters[index + offset] : nil
    }

    mutating func alternation() -> Group {
        var alternatives = [sequence()]
        while current == "|" {
            index += 1
            alternatives.append(sequence())
        }
        return Group(alternatives: alternatives)
    }

    mutating func sequence() -> [Part] {
        var parts: [Part] = []
        while true {
            skipFreeSpacing()
            guard let character = current, character != "|", character != ")" else { break }
            let start = index
            guard let atom = atom() else { continue }
            parts.append(part(from: atom, startingAt: start))
        }
        return parts
    }

    /// Skips whitespace and `#` comments once `(?x)` is on.
    mutating func skipFreeSpacing() {
        guard freeSpacing else { return }
        while let character = current {
            if character.isWhitespace {
                index += 1
            } else if character == "#" {
                while let next = current, next != "\n" { index += 1 }
            } else {
                return
            }
        }
    }

    /// Reads one atom, or returns `nil` for one that matches no text (an anchor, a lookaround, a
    /// comment or an inline flag).
    mutating func atom() -> Atom? {
        guard let character = current else { return nil }
        switch character {
        case "(":
            return group()
        case "[":
            return .characters(characterClass())
        case "\\":
            return escape()
        case "^", "$":
            index += 1
            return nil
        case ".":
            index += 1
            return .characters(.anything)
        default:
            index += 1
            var set = MatchableCharacters()
            set.insert(character)
            return .characters(set)
        }
    }

    mutating func group() -> Atom? {
        index += 1
        var atomic = false
        var lookaround = false
        if current == "?" {
            index += 1
            switch current {
            case "#":
                while let character = current, character != ")" { index += 1 }
                index += 1
                return nil
            case ":":
                index += 1
            case "=", "!":
                lookaround = true
                index += 1
            case ">":
                atomic = true
                index += 1
            case "<" where peek(1) == "=" || peek(1) == "!":
                lookaround = true
                index += 2
            case "<":
                while let character = current, character != ">" { index += 1 }
                index += 1
            default:
                var flags = ""
                while let character = current, character != ")", character != ":" {
                    flags.append(character)
                    index += 1
                }
                applyInlineFlags(flags)
                let setsFlagsOnly = current == ")"
                index += 1
                if setsFlagsOnly { return nil }
            }
        }
        let inner = alternation()
        if current == ")" { index += 1 }
        return lookaround ? nil : .group(inner, atomic: atomic)
    }

    mutating func applyInlineFlags(_ flags: String) {
        let parts = flags.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.first?.contains("x") == true { freeSpacing = true }
        if parts.count > 1, parts[1].contains("x") { freeSpacing = false }
    }

    mutating func escape() -> Atom? {
        index += 1
        guard let character = current else { return nil }
        index += 1
        if let set = MatchableCharacters.classEscape(character) { return .characters(set) }
        switch character {
        case "Q":
            var set = MatchableCharacters()
            var quoted = false
            while let next = current, !(next == "\\" && peek(1) == "E") {
                set.insert(next)
                quoted = true
                index += 1
            }
            index += 2
            return quoted ? .characters(set) : nil
        case "b", "B", "A", "z", "Z", "G":
            return nil
        case "p", "P":
            let name = braced()
            let set = MatchableCharacters.property(name)
            return .characters(character == "p" ? set : .anything)
        case "x", "u":
            return .characters(codePoint(after: character))
        case "N", "c", "0", "o":
            _ = braced()
            return .characters(.anything)
        case "k", "g":
            _ = braced()
            return .backreference
        case "t", "n", "r", "f", "e", "a":
            let codes: [Character: UInt8] = ["t": 9, "n": 10, "r": 13, "f": 12, "e": 27, "a": 7]
            var set = MatchableCharacters()
            set.insertASCII(codes[character] ?? 0)
            return .characters(set)
        default:
            if character.isNumber { return .backreference }
            var set = MatchableCharacters()
            set.insert(character)
            return .characters(set)
        }
    }

    /// The character a `\xhh`, `\x{h...}` or `\uhhhh` escape names, or anything if it cannot be read.
    mutating func codePoint(after letter: Character) -> MatchableCharacters {
        var digits = braced()
        if digits.isEmpty {
            let count = letter == "x" ? 2 : 4
            while digits.count < count, let character = current, character.isHexDigit {
                digits.append(character)
                index += 1
            }
        }
        guard let value = UInt32(digits, radix: 16), let scalar = Unicode.Scalar(value) else { return .anything }
        var set = MatchableCharacters()
        set.insert(Character(scalar))
        return set
    }

    /// Reads a `{...}` or `<...>` argument after an escape letter, if there is one.
    mutating func braced() -> String {
        guard let open = current, open == "{" || open == "<" else { return "" }
        let close: Character = open == "{" ? "}" : ">"
        index += 1
        var content = ""
        while let character = current, character != close {
            content.append(character)
            index += 1
        }
        index += 1
        return content
    }

    /// Reads a bracket expression. Set operations and nested sets are read as matching anything.
    mutating func characterClass() -> MatchableCharacters {
        index += 1
        var negated = false
        if current == "^" {
            negated = true
            index += 1
        }
        var set = MatchableCharacters()
        var exact = true
        var first = true
        while let character = current {
            if character == "]", !first {
                index += 1
                break
            }
            first = false
            switch character {
            case "[":
                exact = false
                skipNestedClass()
            case "\\":
                index += 1
                guard let escaped = current else { break }
                index += 1
                if let escapedSet = MatchableCharacters.classEscape(escaped) {
                    set = set.union(escapedSet)
                } else if escaped == "p" || escaped == "P" {
                    let name = braced()
                    set = set.union(escaped == "p" ? MatchableCharacters.property(name) : .anything)
                } else if escaped.isLetter || escaped.isNumber {
                    _ = braced()
                    set = set.union(.anything)
                } else {
                    set.insert(escaped)
                }
            case "&" where peek(1) == "&", "-" where peek(1) == "-":
                exact = false
                index += 2
            default:
                index += 1
                if current == "-", let end = peek(1), end != "]" {
                    index += 2
                    set.insertRange(from: character, to: end)
                } else {
                    set.insert(character)
                }
            }
        }
        if !exact { return .anything }
        guard negated else { return set }
        var inverted = set.inverted
        inverted.otherLetters = inverted.otherLetters || set.otherLetters
        inverted.otherDigits = inverted.otherDigits || set.otherDigits
        inverted.otherSpaces = inverted.otherSpaces || set.otherSpaces
        inverted.otherRest = inverted.otherRest || set.otherRest
        return inverted
    }

    mutating func skipNestedClass() {
        var depth = 0
        while let character = current {
            index += 1
            switch character {
            case "\\": index += 1
            case "[": depth += 1
            case "]":
                depth -= 1
                if depth == 0 { return }
            default: break
            }
        }
    }

    mutating func quantifier() -> Quantifier? {
        skipFreeSpacing()
        let bounds: (Int, Int?)
        switch current {
        case "*":
            index += 1
            bounds = (0, nil)
        case "+":
            index += 1
            bounds = (1, nil)
        case "?":
            index += 1
            bounds = (0, 1)
        case "{":
            guard let read = braceBounds() else { return nil }
            bounds = read
        default:
            return nil
        }
        var possessive = false
        if current == "+" {
            possessive = true
            index += 1
        } else if current == "?" {
            index += 1
        }
        return Quantifier(minimum: bounds.0, maximum: bounds.1, possessive: possessive)
    }

    /// Reads `{n}`, `{n,}` or `{n,m}`; anything else is left for the atom that follows.
    mutating func braceBounds() -> (Int, Int?)? {
        var cursor = index + 1
        func number() -> Int? {
            var digits = ""
            while cursor < characters.count, characters[cursor].isASCII, characters[cursor].isNumber {
                digits.append(characters[cursor])
                cursor += 1
            }
            return Int(digits)
        }
        guard let minimum = number() else { return nil }
        var maximum: Int? = minimum
        if cursor < characters.count, characters[cursor] == "," {
            cursor += 1
            maximum = number()
        }
        guard cursor < characters.count, characters[cursor] == "}" else { return nil }
        index = cursor + 1
        return (minimum, maximum)
    }

    mutating func part(from atom: Atom, startingAt start: Int) -> Part {
        let base: Part
        var repeatable: Group?
        switch atom {
        case .characters(let set):
            base = Part(characters: set, required: true, backtracks: false)
        case .group(let inner, let atomic):
            base = Part(
                characters: inner.characters, required: inner.alwaysMatchesText, backtracks: !atomic && inner.backtracks
            )
            if !atomic { repeatable = inner }
        case .backreference:
            base = Part(characters: .anything, required: false, backtracks: true)
        }
        guard let quantifier = quantifier() else { return base }
        if let repeatable, quantifier.repeatsMoreThanOnce, !quantifier.possessive, repeatable.isAmbiguousWhenRepeated,
            finding == nil
        {
            finding = String(characters[start..<min(index, characters.count)])
        }
        return Part(
            characters: base.characters,
            required: base.required && quantifier.minimum > 0,
            backtracks: !quantifier.possessive && (base.backtracks || quantifier.varies))
    }
}
