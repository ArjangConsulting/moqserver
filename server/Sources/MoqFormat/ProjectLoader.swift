import Foundation
import Logging
import MoqCore
import Yams

private let logger = Logger(label: "moqserver.format.ProjectLoader")

/// Loads a .moqproj directory from disk into domain models.
public struct ProjectLoader: ProjectLoading {
    public init() {}

    public func load(from path: String) throws -> MoqProject {
        logger.info("Loading project from \(path)")
        let fm = FileManager.default
        let projectPath = (path as NSString).standardizingPath

        // Verify the directory exists
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: projectPath, isDirectory: &isDir), isDir.boolValue else {
            throw ProjectLoadError.notADirectory(projectPath)
        }

        // Load project.yml
        let manifestPath = (projectPath as NSString).appendingPathComponent("project.yml")
        guard fm.fileExists(atPath: manifestPath) else {
            throw ProjectLoadError.missingManifest(manifestPath)
        }
        let manifestYAML = try String(contentsOfFile: manifestPath, encoding: .utf8)
        let manifest: ProjectManifest
        do {
            manifest = try YAMLDecoder().decode(ProjectManifest.self, from: manifestYAML)
            logger.debug("Manifest loaded: \(manifest.name)")
        } catch {
            throw ProjectLoadError.invalidManifest(manifestPath, error)
        }

        // Load endpoint files from endpoints/
        let endpointsDir = (projectPath as NSString).appendingPathComponent("endpoints")
        guard fm.fileExists(atPath: endpointsDir, isDirectory: &isDir), isDir.boolValue else {
            throw ProjectLoadError.missingEndpointsDirectory(endpointsDir)
        }

        let endpointFiles = try fm.contentsOfDirectory(atPath: endpointsDir)
            .filter { $0.hasSuffix(".yml") || $0.hasSuffix(".yaml") }
            .sorted()

        logger.debug("Found \(endpointFiles.count) endpoint file(s) in \(endpointsDir)")

        // An empty endpoints/ directory is a structurally valid (if incomplete) project: it lets
        // a work-in-progress bundle be saved and reopened while it's being authored. Requiring at
        // least one endpoint is a semantic rule enforced by ProjectValidator, not the loader.

        var endpoints: [EndpointDocument] = []
        for file in endpointFiles {
            let filePath = (endpointsDir as NSString).appendingPathComponent(file)
            let yaml = try String(contentsOfFile: filePath, encoding: .utf8)
            do {
                let endpoint = try YAMLDecoder().decode(EndpointDocument.self, from: yaml)
                endpoints.append(endpoint)
            } catch {
                let failure = ProjectLoadError.invalidEndpointFile(filePath, error)
                logger.error("\(failure)")
                throw failure
            }
        }

        logger.info("Project loaded: \(manifest.name) with \(endpoints.count) endpoint(s)")
        return MoqProject(manifest: manifest, endpoints: endpoints, projectPath: projectPath)
    }
}

/// Errors that can occur when loading a .moqproj directory.
///
/// These are structural failures only — the bundle could not be parsed into a `MoqProject` at
/// all. A structurally valid but semantically incomplete project (e.g. zero endpoints) loads
/// successfully; use `ProjectValidator` to check semantic validity.
public enum ProjectLoadError: Error, CustomStringConvertible {
    case notADirectory(String)
    case missingManifest(String)
    case invalidManifest(String, Error)
    case missingEndpointsDirectory(String)
    case invalidEndpointFile(String, Error)

    public var description: String {
        switch self {
        case .notADirectory(let path):
            return "Not a directory: \(path)"
        case .missingManifest(let path):
            return "Missing project.yml at: \(path)"
        case .invalidManifest(let path, let error):
            return "Invalid project.yml at \(path): \(DocumentDecodingProblem.describe(error))"
        case .missingEndpointsDirectory(let path):
            return "Missing endpoints/ directory at: \(path)"
        case .invalidEndpointFile(let path, let error):
            return "Invalid endpoint file \(path): \(DocumentDecodingProblem.describe(error))"
        }
    }
}
