import Testing

@testable import MoqRuntime

@Suite("Ambiguous repeated groups in matchesRegex patterns")
struct RegexBacktrackingCheckTests {
    @Test(
        "Repeated groups whose passes can split the same text many ways are found",
        arguments: [
            ("^(a+)+$", "(a+)+"),
            ("(?:a*)*b", "(?:a*)*"),
            ("^(\\w+\\s?)*$", "(\\w+\\s?)*"),
            ("^(\\d+\\s?)+$", "(\\d+\\s?)+"),
            ("(x+x+)+y", "(x+x+)+"),
            ("((ab)+)+c", "((ab)+)+"),
            ("^(a{1,3})+$", "(a{1,3})+"),
            ("(a+?)+?z", "(a+?)+?"),
            ("(a+){2,}", "(a+){2,}"),
            ("(a+){3}$", "(a+){3}"),
            ("(?<word>\\d+)*!", "(?<word>\\d+)*"),
            ("(?i:[a-z]+)+$", "(?i:[a-z]+)+"),
            ("(?=x)(b|c+)+", "(b|c+)+"),
            ("(\\s+|,)+", "(\\s+|,)+"),
            ("^\"(?:[^\"\\\\]+|\\\\.)*\"$", "(?:[^\"\\\\]+|\\\\.)*"),
            ("^(\\w\\w*)+$", "(\\w\\w*)+"),
            ("^([a-zA-Z][a-zA-Z0-9]*)+$", "([a-zA-Z][a-zA-Z0-9]*)+"),
            ("^(a\\d+|a\\w+)+$", "(a\\d+|a\\w+)+"),
            ("^(.*a){12}$", "(.*a){12}"),
            ("(?x)^( a+ )+$", "( a+ )+"),
            ("^(\\x61+)+$", "(\\x61+)+"),
        ])
    func found(pattern: String, group: String) {
        #expect(RegexBacktrackingCheck.ambiguousRepeatedGroup(in: pattern) == group)
    }

    @Test(
        "Patterns where something marks the end of each pass are allowed",
        arguments: [
            "^[a-z]+(\\.[a-z]+)*$",
            "^(\\d+,)*\\d+$",
            "^([a-z]+-)+[a-z]+$",
            "^\\w+(\\s+\\w+)*$",
            "^\\S+(\\s+\\S+)*$",
            "^(\\w+\\s+)*\\w+$",
            "([a-z]+\\d+)+",
            "(a+b+)+",
            "(a\\d*)+",
            "(\\w++\\s?)*",
            "((?>\\w+)\\s?)*",
            "^\\p{L}+(?:\\s\\p{L}+)*$",
            "^(\\d{1,3}\\.){3}\\d{1,3}$",
            "^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$",
            "^(\\+\\d{1,3})?\\d{10}$",
            "^\\d{4}-\\d{2}-\\d{2}(T\\d{2}:\\d{2}(:\\d{2})?)?$",
            "^[^@\\s]+@[^@\\s]+\\.[a-z]{2,}$",
            "^https?://[^/\\s]+(/[^/\\s?#]+)*/?$",
            "^(ab)+$",
            "^(a+)$",
            "(a+)?b",
            "(a++)+",
            "(?>a+)+",
            "[(a+)+]",
            "\\(a+\\)+",
            "\\Q(a+)+\\E",
            "(?#a list)(\\d+,)*",
            "^(?i)[a-z]+@[a-z.]+$",
            "(a|aa)+",
        ])
    func allowed(pattern: String) {
        #expect(RegexBacktrackingCheck.ambiguousRepeatedGroup(in: pattern) == nil)
    }
}
