import Foundation
import Logging

private let logger = Logger(label: "moqserver.core.ProjectVariables")

/// Project variables: `variables:` in `project.yml`, and the values one server run uses for them.
///
/// A variable has a default in the bundle. A run can override it from the environment
/// (`MOQ_VAR_<name>`) or from arguments (`name=value`): an argument wins over the environment,
/// which wins over the default. Overrides are never written to the bundle.
///
/// Errors and log lines name variables and where a value came from, never the value itself.
public enum ProjectVariables {
    /// What a variable name must match. Names are case-sensitive.
    public static let namePattern = "^[A-Za-z_][A-Za-z0-9_]*$"

    /// Prefix of the environment variables that override project variables.
    public static let environmentPrefix = "MOQ_VAR_"

    public static func isValidName(_ name: String) -> Bool {
        guard let first = name.utf8.first, isNameStart(first) else { return false }
        return name.utf8.allSatisfy(isNameContinuation)
    }

    /// Whether `value` holds a control character (Unicode category Cc, which includes tab, CR,
    /// LF and NUL). A variable value may not, wherever it comes from.
    public static func containsControlCharacter(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// The values for one run: every declared variable, with overrides applied.
    ///
    /// Declared names and default values are not checked here; `ProjectValidator` reports
    /// those against the bundle. An override for a name the project does not declare throws.
    public static func resolve(declared: [String: String]?, overrides: VariableOverrides) throws -> ResolvedVariables {
        var entries: [String: ResolvedVariables.Entry] = [:]
        for (name, value) in declared ?? [:] {
            entries[name] = ResolvedVariables.Entry(value: value, source: .projectDefault)
        }
        for override in overrides.effective {
            guard entries[override.name] != nil else {
                throw VariableError.undeclared(name: override.name, source: override.source)
            }
            entries[override.name] = ResolvedVariables.Entry(value: override.value, source: override.source)
            logger.debug("Variable '\(override.name)' overridden by \(override.source)")
        }
        logger.debug("Resolved \(entries.count) variable(s), \(overrides.effective.count) overridden")
        return ResolvedVariables(entries: entries)
    }

    static func isNameStart(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x5F
    }

    static func isNameContinuation(_ byte: UInt8) -> Bool {
        isNameStart(byte) || (0x30...0x39).contains(byte)
    }
}

/// Where a variable's value comes from.
public enum VariableSource: Sendable, Hashable, CustomStringConvertible {
    /// The default under `variables:` in `project.yml`.
    case projectDefault
    /// An environment variable, `MOQ_VAR_<name>` unless another prefix was given.
    case environment(variable: String)
    /// A `name=value` argument.
    case argument

    public var description: String {
        switch self {
        case .projectDefault: return "project.yml"
        case .environment(let variable): return "environment variable \(variable)"
        case .argument: return "argument"
        }
    }
}

/// Overrides for one run, from arguments and the environment. Built once; nothing here reads
/// the process environment, so the caller passes it in.
public struct VariableOverrides: Sendable, Equatable {
    /// One overridden name with the value that wins and where it came from.
    public struct Override: Sendable, Equatable {
        public let name: String
        public let value: String
        public let source: VariableSource
    }

    private let arguments: [String: String]
    private let environment: [String: Override]

    /// No overrides: every variable keeps its project default.
    public init() {
        arguments = [:]
        environment = [:]
    }

    /// - Parameters:
    ///   - arguments: `name=value` strings, split at the first `=`. The value may be empty and
    ///     may contain `=`. A missing `=`, an empty or invalid name, a name given twice and a
    ///     value with a control character throw.
    ///   - environment: the process environment, or any dictionary standing in for it. Only keys
    ///     that start with `environmentPrefix` are read; the rest of the key is the name.
    ///   - environmentPrefix: `MOQ_VAR_` unless a caller needs another.
    public init(
        arguments: [String] = [],
        environment: [String: String] = [:],
        environmentPrefix: String = ProjectVariables.environmentPrefix
    ) throws {
        var parsedArguments: [String: String] = [:]
        for (index, argument) in arguments.enumerated() {
            guard let separator = argument.firstIndex(of: "=") else {
                throw VariableError.missingSeparator(argumentIndex: index)
            }
            let name = String(argument[..<separator])
            let value = String(argument[argument.index(after: separator)...])
            try Self.check(name: name, value: value, source: .argument)
            guard parsedArguments[name] == nil else { throw VariableError.duplicateArgument(name: name) }
            parsedArguments[name] = value
        }

        var parsedEnvironment: [String: Override] = [:]
        for (key, value) in environment where key.hasPrefix(environmentPrefix) {
            let name = String(key.dropFirst(environmentPrefix.count))
            let source = VariableSource.environment(variable: key)
            try Self.check(name: name, value: value, source: source)
            parsedEnvironment[name] = Override(name: name, value: value, source: source)
        }

        self.arguments = parsedArguments
        self.environment = parsedEnvironment
    }

    public var isEmpty: Bool { arguments.isEmpty && environment.isEmpty }

    /// Every overridden name with the value and source that win, sorted by name.
    public var effective: [Override] {
        var winners = environment
        for (name, value) in arguments {
            winners[name] = Override(name: name, value: value, source: .argument)
        }
        return winners.values.sorted { $0.name < $1.name }
    }

    private static func check(name: String, value: String, source: VariableSource) throws {
        guard !name.isEmpty else { throw VariableError.emptyName(source: source) }
        guard ProjectVariables.isValidName(name) else { throw VariableError.invalidName(name: name, source: source) }
        guard !ProjectVariables.containsControlCharacter(value) else {
            throw VariableError.controlCharacterInValue(name: name, source: source)
        }
    }
}

/// The variable values for one run. Made only by ``ProjectVariables/resolve(declared:overrides:)``.
public struct ResolvedVariables: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        let value: String
        let source: VariableSource
    }

    private let entries: [String: Entry]

    init(entries: [String: Entry]) {
        self.entries = entries
    }

    /// Every declared name, sorted.
    public var names: [String] { entries.keys.sorted() }

    public var isEmpty: Bool { entries.isEmpty }

    /// The value for `name`, or nil when the project does not declare it.
    public func value(of name: String) -> String? {
        entries[name]?.value
    }

    /// Where the value for `name` comes from, or nil when the project does not declare it.
    public func source(of name: String) -> VariableSource? {
        entries[name]?.source
    }

    /// Names whose value comes from an override rather than the project default, sorted.
    public var overriddenNames: [String] {
        entries.filter { $0.value.source != .projectDefault }.keys.sorted()
    }
}

/// A variable override that cannot be used. Messages name the variable and its source, never
/// the value.
public enum VariableError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The argument at this zero-based position has no `=`.
    case missingSeparator(argumentIndex: Int)
    case emptyName(source: VariableSource)
    case invalidName(name: String, source: VariableSource)
    case duplicateArgument(name: String)
    case controlCharacterInValue(name: String, source: VariableSource)
    /// An override for a name the project does not declare under `variables:`.
    case undeclared(name: String, source: VariableSource)

    public var description: String {
        switch self {
        case .missingSeparator(let index):
            return "Variable override \(index + 1) must have the form name=value."
        case .emptyName(let source):
            return "A variable override from \(source) has an empty name."
        case .invalidName(let name, let source):
            return "Variable name \"\(name)\" from \(source) must match \(ProjectVariables.namePattern)."
        case .duplicateArgument(let name):
            return "Variable \"\(name)\" is overridden by more than one argument."
        case .controlCharacterInValue(let name, let source):
            return "The value for variable \"\(name)\" from \(source) contains a control character."
        case .undeclared(let name, let source):
            return "Variable \"\(name)\" from \(source) is not declared under variables: in project.yml."
        }
    }
}
