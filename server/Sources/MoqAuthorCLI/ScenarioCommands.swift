import ArgumentParser
import MoqService

public struct ScenarioListCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Print the scenarios project.yml declares, sorted by name, with the variant each endpoint id serves"
    )

    @Option(name: .long, help: "Path to a .moqproj bundle")
    var project: String

    public init() {}

    public mutating func run() async throws {
        do {
            let (service, handle) = try await openExistingProject(project, allowNetworkImport: false)
            try printJSON(try await service.scenarioState(handle: handle))
        } catch {
            printError(error)
            throw ExitCode.failure
        }
    }
}
