import Foundation
import Testing

@testable import MoqCore

@Suite("Project variables resolve defaults, environment and argument overrides")
struct ProjectVariablesTests {
    @Test("Names start with a letter or underscore and hold only letters, digits and underscores")
    func names() {
        for name in ["a", "baseURL", "_", "_private", "API_HOST_2"] {
            #expect(ProjectVariables.isValidName(name), "\(name)")
        }
        for name in ["", "2fast", "base-url", "base.url", "with space", "caf\u{E9}", "{{x}}"] {
            #expect(!ProjectVariables.isValidName(name), "\(name)")
        }
    }

    @Test("Control characters, tab included, are detected; ordinary text is not")
    func controlCharacters() {
        #expect(ProjectVariables.containsControlCharacter("a\nb"))
        #expect(ProjectVariables.containsControlCharacter("a\tb"))
        #expect(ProjectVariables.containsControlCharacter("\u{0}"))
        #expect(ProjectVariables.containsControlCharacter("\u{7F}"))
        #expect(ProjectVariables.containsControlCharacter("\u{85}"))
        #expect(!ProjectVariables.containsControlCharacter("http://api.example.test:8080/v1?q=caf\u{E9} \u{1F600}"))
        #expect(!ProjectVariables.containsControlCharacter(""))
    }

    @Test("Without overrides every declared variable keeps its default")
    func defaultsOnly() throws {
        let resolved = try ProjectVariables.resolve(
            declared: ["host": "http://api.example.test", "empty": ""], overrides: VariableOverrides())
        #expect(resolved.names == ["empty", "host"])
        #expect(resolved.value(of: "host") == "http://api.example.test")
        #expect(resolved.value(of: "empty") == "")
        #expect(resolved.source(of: "host") == .projectDefault)
        #expect(resolved.overriddenNames.isEmpty)
        #expect(resolved.value(of: "missing") == nil)
        #expect(try ProjectVariables.resolve(declared: nil, overrides: VariableOverrides()).isEmpty)
    }

    @Test("An argument wins over the environment, which wins over the default")
    func precedence() throws {
        let overrides = try VariableOverrides(
            arguments: ["a=from-argument"],
            environment: ["MOQ_VAR_a": "from-environment", "MOQ_VAR_b": "from-environment", "PATH": "/usr/bin"])
        let resolved = try ProjectVariables.resolve(
            declared: ["a": "default", "b": "default", "c": "default"], overrides: overrides)

        #expect(resolved.value(of: "a") == "from-argument")
        #expect(resolved.source(of: "a") == .argument)
        #expect(resolved.value(of: "b") == "from-environment")
        #expect(resolved.source(of: "b") == .environment(variable: "MOQ_VAR_b"))
        #expect(resolved.value(of: "c") == "default")
        #expect(resolved.source(of: "c") == .projectDefault)
        #expect(resolved.overriddenNames == ["a", "b"])
    }

    @Test("An argument splits at the first equals sign, so the value may hold more of them")
    func splitAtFirstEquals() throws {
        let overrides = try VariableOverrides(arguments: ["query=a=1&b=2"])
        #expect(overrides.effective == [.init(name: "query", value: "a=1&b=2", source: .argument)])
    }

    @Test("An empty override replaces the default with an empty string")
    func emptyOverride() throws {
        let fromArgument = try ProjectVariables.resolve(
            declared: ["v": "default"], overrides: try VariableOverrides(arguments: ["v="]))
        #expect(fromArgument.value(of: "v") == "")
        #expect(fromArgument.source(of: "v") == .argument)

        let fromEnvironment = try ProjectVariables.resolve(
            declared: ["v": "default"], overrides: try VariableOverrides(environment: ["MOQ_VAR_v": ""]))
        #expect(fromEnvironment.value(of: "v") == "")
    }

    @Test("An override for an undeclared name fails and names its source")
    func unknownOverride() throws {
        #expect(throws: VariableError.undeclared(name: "port", source: .argument)) {
            try ProjectVariables.resolve(
                declared: ["host": "h"], overrides: try VariableOverrides(arguments: ["port=1"]))
        }
        #expect(throws: VariableError.undeclared(name: "port", source: .environment(variable: "MOQ_VAR_port"))) {
            try ProjectVariables.resolve(
                declared: nil, overrides: try VariableOverrides(environment: ["MOQ_VAR_port": "1"]))
        }
        let error = VariableError.undeclared(name: "port", source: .environment(variable: "MOQ_VAR_port"))
        #expect(error.description.contains("MOQ_VAR_port"))
        #expect(error.description.contains("\"port\""))
    }

    @Test("The same name given twice as an argument fails")
    func duplicateArgument() {
        #expect(throws: VariableError.duplicateArgument(name: "v")) {
            try VariableOverrides(arguments: ["v=1", "w=2", "v=3"])
        }
    }

    @Test("Malformed arguments fail without echoing the value")
    func malformedArguments() {
        #expect(throws: VariableError.missingSeparator(argumentIndex: 1)) {
            try VariableOverrides(arguments: ["a=1", "secret-looking-text"])
        }
        #expect(throws: VariableError.emptyName(source: .argument)) {
            try VariableOverrides(arguments: ["=value"])
        }
        #expect(throws: VariableError.invalidName(name: "base-url", source: .argument)) {
            try VariableOverrides(arguments: ["base-url=x"])
        }
        #expect(throws: VariableError.controlCharacterInValue(name: "v", source: .argument)) {
            try VariableOverrides(arguments: ["v=line\nbreak"])
        }
        #expect(!VariableError.missingSeparator(argumentIndex: 1).description.contains("secret-looking-text"))
        #expect(!VariableError.controlCharacterInValue(name: "v", source: .argument).description.contains("line"))
    }

    @Test("Environment keys are read by prefix only, and a bad name under the prefix fails")
    func environmentPrefix() throws {
        let overrides = try VariableOverrides(
            environment: ["MOQ_VAR_host": "h", "moq_var_lower": "ignored", "HOME": "/home/user"])
        let expected = VariableOverrides.Override(
            name: "host", value: "h", source: .environment(variable: "MOQ_VAR_host"))
        #expect(overrides.effective == [expected])

        let custom = try VariableOverrides(environment: ["APP_host": "h", "MOQ_VAR_x": "y"], environmentPrefix: "APP_")
        #expect(custom.effective.map(\.name) == ["host"])

        #expect(throws: VariableError.emptyName(source: .environment(variable: "MOQ_VAR_"))) {
            try VariableOverrides(environment: ["MOQ_VAR_": "x"])
        }
        #expect(throws: VariableError.invalidName(name: "a.b", source: .environment(variable: "MOQ_VAR_a.b"))) {
            try VariableOverrides(environment: ["MOQ_VAR_a.b": "x"])
        }
    }

    @Test("No overrides is empty")
    func emptyOverrides() throws {
        #expect(VariableOverrides().isEmpty)
        #expect(try VariableOverrides(arguments: [], environment: ["PATH": "/bin"]).isEmpty)
        #expect(try !VariableOverrides(arguments: ["a=b"]).isEmpty)
    }
}
