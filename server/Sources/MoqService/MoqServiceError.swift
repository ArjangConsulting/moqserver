import MoqCore
import MoqFormat

/// Errors `MoqService` raises that aren't already covered by `ProjectStoreError` / `ProjectLoadError`.
public enum MoqServiceError: Error, CustomStringConvertible, Equatable, Sendable {
    case noProjectOpen
    case unsavedChanges
    case unknownSession(String)
    case endpointNotFound(String)
    case networkImportDisabled
    case importReadFailed(String)
    case importParseFailed(String)
    case importFetchFailed(String)
    /// An add-on id or config that validation refuses; `code` is the validator's, e.g. `E_UNKNOWN_ADDON`.
    case addonRejected(code: String, message: String)
    case addonInUse(id: String, endpointIDs: [String])
    /// A variable name that doesn't match ``ProjectVariables/namePattern``.
    case invalidVariableName(String)
    /// A variable value with a control character. Names the variable, never the value.
    case invalidVariableValue(name: String)
    case variableNotFound(String)

    public var description: String {
        switch self {
        case .noProjectOpen:
            return "No project is open in this session. Create or open one first."
        case .unsavedChanges:
            return "The current project has unsaved changes. Save first, or pass force to discard them."
        case .unknownSession(let handle):
            return "No session with handle \"\(handle)\". It may have been closed already."
        case .endpointNotFound(let id):
            return "No endpoint with id: \(id)"
        case .networkImportDisabled:
            return
                "URL import is disabled. Set MOQ_ALLOW_NETWORK_IMPORT=1 on the service process to enable it, or provide a local file path instead."
        case .importReadFailed(let path):
            return "Could not read file: \(path)"
        case .importParseFailed(let detail):
            return "Failed to parse import source: \(detail)"
        case .importFetchFailed(let detail):
            return "Failed to fetch import source: \(detail)"
        case .addonRejected(_, let message):
            return message
        case .addonInUse(let id, let endpointIDs):
            return
                "Add-on \"\(id)\" is still used by request_match.addons in: \(endpointIDs.joined(separator: ", ")). "
                + "Remove those matches first."
        case .invalidVariableName(let name):
            return "Variable name \"\(name)\" must start with a letter or underscore and contain only "
                + "letters, digits and underscores (\(ProjectVariables.namePattern))."
        case .invalidVariableValue(let name):
            return "The value for variable \"\(name)\" contains a control character (tab, line break or NUL). "
                + "Use a value on a single line without control characters."
        case .variableNotFound(let name):
            return
                "No variable named \"\(name)\" is declared in project.yml. Run `variable list` to see the declared names."
        }
    }

    /// A stable machine-readable code, shared by every transport adapter (MCP, JSON-RPC) so a
    /// calling agent or Studio's error UI can branch on `code` rather than parse `description`.
    public var code: String {
        switch self {
        case .noProjectOpen: return "E_NO_PROJECT_OPEN"
        case .unsavedChanges: return "E_UNSAVED_CHANGES"
        case .unknownSession: return "E_UNKNOWN_SESSION"
        case .endpointNotFound: return "E_ENDPOINT_NOT_FOUND"
        case .networkImportDisabled: return "E_NETWORK_IMPORT_DISABLED"
        case .importReadFailed: return "E_IMPORT_READ_FAILED"
        case .importParseFailed: return "E_IMPORT_PARSE_FAILED"
        case .importFetchFailed: return "E_IMPORT_FETCH_FAILED"
        case .addonRejected(let code, _): return code
        case .addonInUse: return "E_ADDON_IN_USE"
        case .invalidVariableName: return "E_INVALID_VARIABLE_NAME"
        case .invalidVariableValue: return "E_INVALID_VARIABLE_VALUE"
        case .variableNotFound: return "E_VARIABLE_NOT_FOUND"
        }
    }
}

/// Maps any error `MoqService` can throw to a stable `(code, message)` pair. Transport adapters
/// use this instead of re-deriving their own mapping, so MCP and JSON-RPC never disagree about
/// what a given failure is called.
public func moqServiceErrorCode(_ error: Error) -> (code: String, message: String) {
    switch error {
    case let error as MoqServiceError:
        return (error.code, error.description)
    case let error as ProjectStoreError:
        return (projectStoreErrorCode(error), error.description)
    case let error as ProjectLoadError:
        return ("E_LOAD_FAILED", error.description)
    case let error as ProjectValidationInputError:
        return ("E_RESERVED_PATH", error.description)
    default:
        return ("E_INTERNAL", "\(error)")
    }
}

private func projectStoreErrorCode(_ error: ProjectStoreError) -> String {
    switch error {
    case .projectAlreadyExists: return "E_PROJECT_ALREADY_EXISTS"
    case .endpointNotFound: return "E_ENDPOINT_NOT_FOUND"
    case .endpointAlreadyExists: return "E_ENDPOINT_ALREADY_EXISTS"
    case .endpointIDMismatch: return "E_ENDPOINT_ID_MISMATCH"
    case .variantNotFound: return "E_VARIANT_NOT_FOUND"
    case .invalidEndpointID: return "E_INVALID_ENDPOINT_ID"
    case .invalidFixturePath: return "E_INVALID_FIXTURE_PATH"
    case .fixtureNotFound: return "E_FIXTURE_NOT_FOUND"
    case .projectBusy: return "E_PROJECT_BUSY"
    case .projectChangedOnDisk: return "E_PROJECT_CHANGED"
    case .projectRecoveryRequired: return "E_PROJECT_RECOVERY_REQUIRED"
    }
}
