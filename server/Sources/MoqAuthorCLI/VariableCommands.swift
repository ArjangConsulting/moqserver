import ArgumentParser
import MoqCore
import MoqService

public struct VariableListCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Print the variables project.yml declares, with their default values, sorted by name"
    )

    @Option(name: .long, help: "Path to a .moqproj bundle")
    var project: String

    public init() {}

    public mutating func run() async throws {
        do {
            let (service, handle) = try await openExistingProject(project, allowNetworkImport: false)
            try printJSON(try await service.variableState(handle: handle))
        } catch {
            printError(error)
            throw ExitCode.failure
        }
    }
}

public struct VariableSetCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Declare a variable in project.yml, or replace the default value of one already declared"
    )

    @Option(name: .long, help: "Path to a .moqproj bundle")
    var project: String

    @Option(
        name: .long,
        help: "Variable name, letters, digits and underscores, not starting with a digit. Case-sensitive.")
    var name: String

    @Option(
        name: .long,
        help:
            "Default value: any text without control characters; empty is allowed. Use --value=-x for a value that starts with a dash."
    )
    var value: String

    public init() {}

    public mutating func run() async throws {
        do {
            let (service, handle) = try await openProjectForEditing(project, allowNetworkImport: false)
            try printJSON(try await service.setVariable(handle: handle, name: name, value: value, autosave: true))
        } catch {
            printError(error)
            throw ExitCode.failure
        }
    }
}

public struct VariableRemoveCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "remove",
        abstract: "Remove a variable from project.yml; responses that still use it are served as written"
    )

    @Option(name: .long, help: "Path to a .moqproj bundle")
    var project: String

    @Option(name: .long, help: "Variable name to remove")
    var name: String

    public init() {}

    public mutating func run() async throws {
        do {
            let (service, handle) = try await openProjectForEditing(project, allowNetworkImport: false)
            try printJSON(try await service.removeVariable(handle: handle, name: name, autosave: true))
        } catch {
            printError(error)
            throw ExitCode.failure
        }
    }
}
