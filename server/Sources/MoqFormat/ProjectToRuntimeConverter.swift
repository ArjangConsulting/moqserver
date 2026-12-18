import Foundation
import Logging
import MoqCore

private let logger = Logger(label: "moqserver.format.ProjectToRuntimeConverter")

/// Converts .moqproj domain models to runtime Endpoint models for serving.
public enum ProjectToRuntimeConverter {

    /// Convert an entire MoqProject to runtime endpoints, serving bodies and headers as written.
    public static func convert(_ project: MoqProject) throws -> [Endpoint] {
        try convertProject(project, variables: nil)
    }

    /// Convert an entire MoqProject to runtime endpoints, rendering variable references.
    ///
    /// Every response header value is rendered as is. A body is rendered unless the variant's
    /// `Content-Type` names a type that is not text (see ``MediaType/isTextual(_:)``); a variant
    /// without one is rendered too. Under a JSON type (``MediaType/isJSON(_:)``) each value is
    /// inserted JSON-string-escaped, otherwise as is. `body_encoding` plays no part: it only says
    /// how the bytes are written in the document. A reference to an undeclared name is served as
    /// written. A header value that holds CR, LF or NUL once rendered throws
    /// ``ProjectConversionError/invalidRenderedHeader(endpointID:variant:header:)``.
    public static func convert(_ project: MoqProject, variables: ResolvedVariables) throws -> [Endpoint] {
        logger.info("Rendering with variables: \(variables.names.joined(separator: ", "))")
        return try convertProject(project, variables: variables)
    }

    private static func convertProject(_ project: MoqProject, variables: ResolvedVariables?) throws -> [Endpoint] {
        logger.info("Converting project '\(project.manifest.name)' to runtime endpoints")
        let endpoints = try project.endpoints.map { doc in
            try convertEndpoint(
                doc,
                defaults: project.manifest.defaults,
                globalRules: project.manifest.globalRules,
                projectPath: project.projectPath,
                variables: variables
            )
        }
        logger.info("Conversion complete: \(endpoints.count) endpoint(s)")
        return endpoints
    }

    /// Convert a single EndpointDocument to a runtime Endpoint. With `variables`, references in
    /// headers and textual bodies are rendered as ``convert(_:variables:)`` describes.
    public static func convertEndpoint(
        _ doc: EndpointDocument,
        defaults: ProjectDefaults,
        globalRules: GlobalRules? = nil,
        projectPath: String,
        variables: ResolvedVariables? = nil
    ) throws -> Endpoint {
        logger.debug("Converting endpoint \(doc.method) \(doc.path)")
        let method = HTTPMethodValue(rawValue: doc.method)
        let key = EndpointKey(method: method, path: doc.path)

        let auth = convertAuth(doc.auth ?? defaults.auth)

        let variants = try doc.variants.map { variant in
            try convertVariant(
                variant, defaults: defaults, projectPath: projectPath, variables: variables, endpointID: doc.id)
        }

        let headerRules = mergeRules(globalRules?.requiredHeaders, doc.requestRules?.headers)
        let queryParamRules = doc.requestRules?.queryParams ?? []
        let cookieRules = doc.requestRules?.cookies ?? []
        let network = mergeNetwork(defaults: defaults.network, override: doc.network)
        let verifyCookies = doc.requestRules?.verifyCookies ?? globalRules?.verifyCookies ?? false

        return Endpoint(
            key: key,
            authRequirement: auth,
            variants: variants,
            queryParamRules: queryParamRules,
            headerRules: headerRules,
            cookieRules: cookieRules,
            verifyCookies: verifyCookies,
            requiresBody: doc.requestRules?.requiresBody ?? false,
            acceptedContentTypes: doc.requestRules?.acceptedContentTypes ?? [],
            operation: doc.operation,
            network: network,
            strictCallCount: doc.strictCallCount ?? false
        )
    }

    /// Bundle scenarios as runtime overrides: scenario name → (`Endpoint.stateKey` → variant).
    /// Endpoint ids the project doesn't contain are skipped; `ProjectValidator` reports them.
    public static func scenarioOverrides(_ project: MoqProject) -> [String: [String: String]] {
        let keysByID = Dictionary(
            project.endpoints.map {
                let key = Endpoint.stateKey(
                    method: HTTPMethodValue(rawValue: $0.method), path: $0.path, operation: $0.operation)
                return ($0.id, key)
            },
            uniquingKeysWith: { first, _ in first })
        var result: [String: [String: String]] = [:]
        for (name, scenario) in project.manifest.scenarios ?? [:] {
            var overrides: [String: String] = [:]
            for (endpointID, variant) in scenario.variants {
                if let key = keysByID[endpointID] { overrides[key] = variant }
            }
            result[name] = overrides
        }
        return result
    }

    // MARK: - Auth Conversion

    static func convertAuth(_ auth: ProjectAuthConfig) -> AuthRequirement {
        guard auth.verify else { return .none }

        switch auth.type {
        case .none:
            return .none
        case .bearer:
            return .bearer
        case .basic:
            return .basic
        case .apiKey:
            return .apiKey(headerName: auth.headerName ?? "X-API-Key")
        case .header:
            return .apiKey(headerName: auth.headerName ?? "X-Custom-Header")
        }
    }

    // MARK: - Variant Conversion

    static func convertVariant(
        _ variant: ProjectVariant,
        defaults: ProjectDefaults,
        projectPath: String,
        variables: ResolvedVariables? = nil,
        endpointID: String = ""
    ) throws -> ResponseVariant {
        guard (100...599).contains(variant.status) else {
            throw ProjectConversionError.invalidStatus(variant.status)
        }
        let statusCode = HTTPStatusCode(code: UInt(variant.status))

        let headers = responseHeaders(variant, variables: variables)
        if variables != nil, let invalid = headers.first(where: { isInvalidHeaderValue($0.1) }) {
            throw ProjectConversionError.invalidRenderedHeader(
                endpointID: endpointID, variant: variant.name, header: invalid.0)
        }

        // Resolve body
        var body: Data?
        if let bodyFile = variant.bodyFile {
            guard let fixtureURL = FixturePathResolver.resolve(bodyFile: bodyFile, projectPath: projectPath) else {
                throw ProjectConversionError.fixtureOutsideProject(bodyFile)
            }
            body = try Data(contentsOf: fixtureURL)
        } else if let bodyValue = variant.body {
            // Shared with fixture materialization in ProjectStore — see InlineBody. Responses on
            // the wire are compact; fixtures on disk are pretty-printed.
            body = try InlineBody.resolve(bodyValue, encoding: variant.bodyEncoding, prettyPrintStructured: false).data
        } else {
            body = nil
        }
        let contentType = servedContentType(headers)
        if let variables, let unrendered = body, rendersBody(contentType: contentType) {
            body = ResponseTemplate.render(
                unrendered, with: variables, escaping: ResponseTemplate.Escaping(contentType: contentType))
        }

        // Calculate delay
        let variantDelay = variant.delayMs ?? 0
        let defaultDelay = defaults.delayMs
        guard variantDelay >= 0, defaultDelay >= 0 else {
            throw ProjectConversionError.invalidDelay
        }
        let (totalDelayMs, overflow) = variantDelay.addingReportingOverflow(defaultDelay)
        guard !overflow else { throw ProjectConversionError.delayOverflow }
        let delay: TimeInterval? = totalDelayMs > 0 ? TimeInterval(totalDelayMs) / 1000.0 : nil

        return ResponseVariant(
            name: variant.name,
            referenceName: variant.referenceName,
            isDefault: variant.isDefault == true,
            statusCode: statusCode,
            headers: headers,
            body: body,
            delay: delay,
            requestMatch: variant.requestMatch,
            stream: variant.stream,
            callCount: variant.callCount
        )
    }

    /// The variant's response headers sorted by name, or `Content-Type: application/json` when
    /// it declares none. With `variables`, every value is rendered without escaping.
    static func responseHeaders(_ variant: ProjectVariant, variables: ResolvedVariables?) -> [(String, String)] {
        var headers: [(String, String)] = []
        for (name, value) in (variant.headers ?? [:]).sorted(by: { $0.key < $1.key }) {
            let rendered = variables.map { ResponseTemplate.render(value, with: $0, escaping: .none) } ?? value
            headers.append((name, rendered))
        }
        if headers.isEmpty {
            headers = [("Content-Type", "application/json")]
        }
        return headers
    }

    /// The `Content-Type` value among `headers`, matched case-insensitively.
    static func servedContentType(_ headers: [(String, String)]) -> String? {
        headers.first { $0.0.caseInsensitiveCompare("Content-Type") == .orderedSame }?.1
    }

    /// Whether variable references in a body served with `contentType` are rendered: yes without
    /// a `Content-Type`, otherwise only for a textual type.
    static func rendersBody(contentType: String?) -> Bool {
        guard MediaType.essence(of: contentType) != nil else { return true }
        return MediaType.isTextual(contentType)
    }

    /// Whether a header value holds CR, LF or NUL, which no response header may.
    static func isInvalidHeaderValue(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0 == "\r" || $0 == "\n" || $0 == "\0" }
    }

    private static func mergeRules(_ globalRules: [RuleMatcher]?, _ endpointRules: [RuleMatcher]?) -> [RuleMatcher] {
        var merged = globalRules ?? []
        for rule in endpointRules ?? [] {
            if let index = merged.firstIndex(where: { $0.name == rule.name }) {
                merged[index] = rule  // endpoint rule overrides global rule with same name
            } else {
                merged.append(rule)
            }
        }
        return merged
    }

    private static func mergeNetwork(defaults: NetworkBehavior, override: NetworkBehavior?) -> NetworkBehavior {
        NetworkBehavior(
            latencyMs: override?.latencyMs ?? defaults.latencyMs,
            jitterMs: override?.jitterMs ?? defaults.jitterMs,
            packetLossPercent: override?.packetLossPercent ?? defaults.packetLossPercent
        )
    }
}

public enum ProjectConversionError: Error, Equatable, CustomStringConvertible {
    case delayOverflow
    case fixtureOutsideProject(String)
    case invalidDelay
    case invalidStatus(Int)
    /// A header value holds CR, LF or NUL once its variable references are rendered.
    case invalidRenderedHeader(endpointID: String, variant: String, header: String)

    public var description: String {
        switch self {
        case .delayOverflow:
            return "Combined default and variant delay_ms exceeds the supported integer range."
        case .fixtureOutsideProject(let bodyFile):
            return "body_file \"\(bodyFile)\" must resolve to a file inside the project's fixtures directory."
        case .invalidDelay:
            return "delay_ms must be non-negative."
        case .invalidStatus(let status):
            return "Variant status \(status) must be between 100 and 599."
        case .invalidRenderedHeader(let endpointID, let variant, let header):
            return "Header \(header) of variant \"\(variant)\" on endpoint \"\(endpointID)\" holds CR, LF or NUL "
                + "once its variables are rendered."
        }
    }
}
