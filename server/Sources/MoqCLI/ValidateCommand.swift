import ArgumentParser
import Foundation
import Logging
import MoqCore
import MoqFormat

private let logger = Logger(label: "moqserver.cli.ValidateCommand")

/// `moqserver validate` — validates a .moqproj directory for correctness.
public struct ValidateCommand: ParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "validate",
        abstract: "Validate a .moqproj project directory"
    )

    @ArgumentParser.Option(name: .long, help: "Path to a .moqproj project directory")
    var project: String

    @ArgumentParser.Option(
        name: .customLong("variable"),
        help: ArgumentHelp(
            "Check the project with this variable override, as name=value, the way serve would use it. "
                + "Wins over MOQ_VAR_<name> in the environment. Repeat for several.")
    )
    var variables: [String] = []

    public init() {}

    public mutating func run() throws {
        logger.info("Validating project", metadata: ["path": "\(project)"])
        let overrides: VariableOverrides
        do {
            overrides = try variableOverrides(environment: ProcessInfo.processInfo.environment)
        } catch {
            logger.error("Invalid variable override", metadata: ["error": "\(error)"])
            print("Invalid variable override: \(error)")
            throw ExitCode.validationFailure
        }

        let loader = ProjectLoader()
        let validator = ProjectValidator()

        let moqProject = try loader.load(from: project)
        let diagnostics = validator.validate(moqProject)

        let errors = diagnostics.filter { $0.severity == .error }
        let warnings = diagnostics.filter { $0.severity == .warning }

        for diagnostic in diagnostics {
            print(diagnostic)
        }

        let conversionProblem = errors.isEmpty ? Self.conversionProblem(moqProject, overrides: overrides) : nil
        if let conversionProblem {
            print("[error] \(conversionProblem)")
        }
        let errorCount = errors.count + (conversionProblem == nil ? 0 : 1)

        if errorCount == 0 && warnings.isEmpty {
            logger.info("Project is valid", metadata: ["name": "\(moqProject.manifest.name)"])
            print("Project \"\(moqProject.manifest.name)\" is valid.")
        } else {
            logger.warning(
                "Project validation issues", metadata: ["errors": "\(errorCount)", "warnings": "\(warnings.count)"])
            print("\n\(errorCount) error(s), \(warnings.count) warning(s)")
        }

        if errorCount > 0 {
            throw ExitCode.failure
        }
    }

    /// This run's variable overrides: `--variable` arguments and `MOQ_VAR_<name>` entries of
    /// `environment`, which `run()` reads from the process once.
    func variableOverrides(environment: [String: String]) throws -> VariableOverrides {
        try VariableOverrides(arguments: variables, environment: environment)
    }

    /// Resolves the variables and converts the project as serve would, without serving it, so an
    /// override for an undeclared name or a header a value breaks is reported here. Nil when the
    /// project converts.
    static func conversionProblem(_ project: MoqProject, overrides: VariableOverrides) -> String? {
        do {
            let variables = try ProjectVariables.resolve(declared: project.manifest.variables, overrides: overrides)
            _ = try ProjectToRuntimeConverter.convert(project, variables: variables)
            return nil
        } catch {
            logger.error("Project does not convert for serving", metadata: ["error": "\(error)"])
            return "\(error)"
        }
    }
}
