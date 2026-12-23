import Foundation
import MoqCore
import Vapor

/// One declared project variable as `GET /_admin/variables` lists it. There is no value, length or
/// fingerprint: a value may be a secret, and every admin caller can read this.
public struct ServerVariable: Content, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        /// The default in `project.yml`.
        case project
        /// `MOQ_VAR_<name>`.
        case environment
        /// `--variable`.
        case argument
    }

    public let name: String
    /// Where the value in use comes from.
    public let source: Source

    public init(name: String, source: Source) {
        self.name = name
        self.source = source
    }

    /// Every variable of `resolved`, sorted by name.
    public static func list(_ resolved: ResolvedVariables) -> [ServerVariable] {
        resolved.names.compactMap { name in
            resolved.source(of: name).map { ServerVariable(name: name, source: Source($0)) }
        }
    }
}

extension ServerVariable.Source {
    init(_ source: VariableSource) {
        switch source {
        case .projectDefault: self = .project
        case .environment: self = .environment
        case .argument: self = .argument
        }
    }
}

/// What `GET /_admin/variables` answers.
struct ServerVariableList: Content, Equatable {
    let variables: [ServerVariable]
}

/// The variables of the bundle a running server serves. A reload replaces them.
public final class RuntimeVariables: @unchecked Sendable {
    private let lock = NSLock()
    private var variables: [ServerVariable]

    public init(_ variables: [ServerVariable] = []) {
        self.variables = variables
    }

    public var current: [ServerVariable] {
        lock.lock()
        defer { lock.unlock() }
        return variables
    }

    func replace(with variables: [ServerVariable]) {
        lock.lock()
        defer { lock.unlock() }
        self.variables = variables
    }
}
