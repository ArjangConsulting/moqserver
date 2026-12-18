import Foundation
import HTTPTypes
import Logging
import MoqAddonKit
import MoqCore
import Vapor

private let logger = Logger(label: "moqserver.runtime.MockHandler")

/// Handles incoming requests by matching them to registered endpoints
/// and selecting the appropriate response variant.
public struct MockHandler: Sendable {
    let store: any MockStoring
    let config: ServerConfig?
    let authValidator: any AuthValidating
    let requestValidator: any RequestValidating
    let addons: ActiveAddons
    /// When true, mock requests without `X-Mock-Session` are rejected instead of using global state.
    let requireSession: Bool
    /// Maximum request-body bytes recorded in history; `0` records none.
    let requestBodyCaptureLimit: Int
    /// `host:port` the server binds, used for `{{baseURL}}` when a request names no host.
    let fallbackAuthority: String
    /// When true, history records request headers, with credential values redacted.
    let captureRequestHeaders: Bool
    /// When true, history records query parameters, with credential values redacted.
    let captureRequestQuery: Bool
    /// Which header and query parameter names are credentials.
    let credentialNames: RuntimeCredentialNames

    public init(
        store: any MockStoring,
        config: ServerConfig? = nil,
        authValidator: (any AuthValidating)? = nil,
        requestValidator: (any RequestValidating)? = nil,
        addons: ActiveAddons = .none,
        requireSession: Bool = false,
        requestBodyCaptureLimit: Int = 0,
        fallbackAuthority: String = "127.0.0.1:8080",
        captureRequestHeaders: Bool = false,
        captureRequestQuery: Bool = false,
        credentialNames: RuntimeCredentialNames = RuntimeCredentialNames()
    ) {
        self.store = store
        self.config = config
        self.authValidator = authValidator ?? AuthValidator(config: config?.auth?.toAuthConfig())
        self.requestValidator = requestValidator ?? RequestValidator()
        self.addons = addons
        self.requireSession = requireSession
        self.requestBodyCaptureLimit = max(0, requestBodyCaptureLimit)
        self.fallbackAuthority = fallbackAuthority
        self.captureRequestHeaders = captureRequestHeaders
        self.captureRequestQuery = captureRequestQuery
        self.credentialNames = credentialNames
    }

    /// Called by the catch-all fallback route for paths not matched by any registered endpoint.
    public func handleNotFound(req: Request) async throws -> Response {
        if let rejection = await missingSessionResponse(req: req) { return rejection }
        try await recordUnmatched(req: req, status: 404, reason: "endpoint not found")
        return notFoundResponse(req: req)
    }

    /// Called for a method the bundle doesn't declare on a path it does serve.
    public func handleMethodNotAllowed(req: Request, allow: String) async throws -> Response {
        if let rejection = await missingSessionResponse(req: req) { return rejection }
        try await recordUnmatched(req: req, status: 405, reason: "method not allowed")
        logger.warning("Method \(req.method) not allowed for \(req.url.path); allowed: \(allow)")
        let errorResponse = ErrorResponse(
            error: "Method \(req.method.rawValue) is not allowed for \(req.url.path)",
            code: "method_not_allowed",
            detail: "Allowed methods: \(allow)",
            hint: "Check available endpoints via GET /_admin/endpoints"
        )
        return Response(
            status: .methodNotAllowed,
            headers: [.contentType: "application/json", .allow: allow],
            body: .init(data: errorResponse.jsonData())
        )
    }

    /// A request named a session that doesn't exist (mistyped, expired, or already released). Record
    /// it in the global history so session checks see it, then answer 404 as before.
    private func unknownSession(req: Request, id: String, endpoint: String?) async -> Abort {
        logger.warning("Rejected \(req.method) \(req.url.path): unknown X-Mock-Session")
        if let root = store as? InMemoryMockStore {
            let facts = await requestFacts(for: req).addons
            await root.recordRequest(
                RequestTrace(
                    id: UUID().uuidString, timestamp: Date().timeIntervalSince1970,
                    method: req.method.rawValue, path: req.url.path, endpoint: endpoint, status: 404,
                    variant: nil, reason: "unknown session", callNumber: nil, addons: traceAnnotations(facts),
                    requestBody: capturedBody(req), requestHeaders: capturedHeaders(req),
                    requestQuery: capturedQuery(req),
                    rejection: RequestRejection(
                        kind: .session, code: "unknown_session",
                        message: "Unknown X-Mock-Session '\(id)': it was never created, expired, or was deleted")))
        }
        return Abort(.notFound, reason: "Unknown mock session")
    }

    /// Records a request that matched no endpoint in the history of its session (or the global one).
    private func recordUnmatched(req: Request, status: Int, reason: String) async throws {
        guard let root = store as? InMemoryMockStore else { return }
        let runtime: InMemoryMockStore
        if let id = req.headers.first(name: .xMockSession) {
            guard let session = await root.runtimeSession(id) else {
                throw await unknownSession(req: req, id: id, endpoint: nil)
            }
            runtime = session
        } else {
            runtime = root
        }
        let facts = await requestFacts(for: req)
        await runtime.recordRequest(
            RequestTrace(
                id: UUID().uuidString, timestamp: Date().timeIntervalSince1970,
                method: req.method.rawValue, path: req.url.path, endpoint: nil, status: status,
                variant: nil, reason: reason, callNumber: nil,
                addons: traceAnnotations(facts.addons), requestBody: capturedBody(req),
                requestHeaders: capturedHeaders(req), requestQuery: capturedQuery(req)))
    }

    /// With `requireSession`, a request that forgot `X-Mock-Session` would otherwise silently read
    /// and mutate global state shared by every test. Reject it (428) and record it in the global
    /// history so the offending call is visible via `GET /_admin/requests` without a session.
    private func missingSessionResponse(req: Request) async -> Response? {
        guard requireSession, req.headers.first(name: .xMockSession) == nil else { return nil }
        logger.warning("Rejected \(req.method) \(req.url.path): missing X-Mock-Session (--require-session)")
        if let root = store as? InMemoryMockStore {
            let facts = await requestFacts(for: req).addons
            await root.recordRequest(
                RequestTrace(
                    id: UUID().uuidString, timestamp: Date().timeIntervalSince1970,
                    method: req.method.rawValue, path: req.url.path, endpoint: nil, status: 428,
                    variant: nil, reason: "missing session", callNumber: nil, addons: traceAnnotations(facts),
                    requestBody: capturedBody(req),
                    requestHeaders: capturedHeaders(req), requestQuery: capturedQuery(req),
                    rejection: RequestRejection(
                        kind: .session, code: "session_required", message: "Missing X-Mock-Session header")))
        }
        let errorResponse = ErrorResponse(
            error: "Missing X-Mock-Session header",
            code: "session_required",
            detail: "Method: \(req.method.rawValue), Path: \(req.url.path)",
            hint: "The server runs with --require-session. Create a session via POST /_admin/sessions and "
                + "send its id as X-Mock-Session on every request."
        )
        return Response(
            status: .preconditionRequired,
            headers: [.contentType: "application/json"],
            body: .init(data: errorResponse.jsonData())
        )
    }

    private func notFoundResponse(req: Request) -> Response {
        logger.warning("No endpoint found for \(req.method) \(req.url.path)")
        let errorResponse = ErrorResponse(
            error: "No mock endpoint found for \(req.method) \(req.url.path)",
            code: "endpoint_not_found",
            detail: "Method: \(req.method.rawValue), Path: \(req.url.path)",
            hint: "Check available endpoints via GET /_admin/endpoints"
        )
        return Response(
            status: .notFound,
            headers: [.contentType: "application/json"],
            body: .init(data: errorResponse.jsonData())
        )
    }

    /// Called by per-endpoint routes. The `matchedKey` is the template key (e.g. `GET /users/{id}`)
    /// for the route that Vapor already matched, so no store lookup is needed for REST endpoints.
    /// GraphQL endpoints still go through the store for operation-level matching.
    public func handle(req: Request, matchedKey: EndpointKey) async throws -> Response {
        if let rejection = await missingSessionResponse(req: req) { return rejection }
        var handler = self
        if let id = req.headers.first(name: .xMockSession) {
            guard let root = store as? InMemoryMockStore, let session = await root.runtimeSession(id) else {
                throw await unknownSession(
                    req: req, id: id, endpoint: "\(matchedKey.method.rawValue) \(matchedKey.path)")
            }
            handler = MockHandler(
                store: session, config: config, authValidator: authValidator, requestValidator: requestValidator,
                addons: addons, requireSession: requireSession, requestBodyCaptureLimit: requestBodyCaptureLimit,
                fallbackAuthority: fallbackAuthority,
                captureRequestHeaders: captureRequestHeaders, captureRequestQuery: captureRequestQuery,
                credentialNames: credentialNames)
        }
        // Add-on facts (H2) are computed once, after the session is resolved and before auth, so
        // request_match.addons (H5) and the history row (H7) read the same values.
        let facts = await requestFacts(for: req)
        let outcome = try await handler.handleResolved(req: req, matchedKey: matchedKey, facts: facts)
        if let runtime = handler.store as? InMemoryMockStore {
            let selection = outcome.selection
            await runtime.recordRequest(
                RequestTrace(
                    id: UUID().uuidString, timestamp: Date().timeIntervalSince1970,
                    method: req.method.rawValue, path: req.url.path,
                    endpoint: "\(matchedKey.method.rawValue) \(matchedKey.path)", status: outcome.response.status.code,
                    variant: selection?.variant, reason: selection?.reason ?? "request rejected",
                    callNumber: selection?.callNumber,
                    addons: traceAnnotations(facts.addons),
                    requestBody: capturedBody(req), requestHeaders: capturedHeaders(req),
                    requestQuery: capturedQuery(req),
                    rejection: selection?.rejection))
        }
        return outcome.response
    }

    private func handleResolved(
        req: Request, matchedKey: EndpointKey, facts: RequestFacts
    ) async throws -> HandlingOutcome {
        let method = HTTPMethodValue(rawValue: req.method.rawValue)
        let path = req.url.path
        logger.debug("Handling request \(req.method) \(path) → \(matchedKey.path)")

        // GraphQL endpoints share a single path; use operation-level store lookup.
        let endpoint: Endpoint
        if let resolved = try await resolveGraphQL(method: method, path: path, req: req) {
            endpoint = resolved
        } else if let stored = await store.lookup(method: matchedKey.method, path: matchedKey.path) {
            endpoint = stored
        } else {
            return HandlingOutcome(response: notFoundResponse(req: req), selection: nil)
        }

        // Auth validation. The context carries every header so API-key requirements read their own
        // header at any nesting depth inside allOf/anyOf.
        let requestHeaders = facts.headers
        let authContext = AuthContext(
            authorizationHeader: req.headers.first(name: .authorization), headers: requestHeaders)
        let authOutcome = authValidator.evaluate(endpoint.authRequirement, context: authContext)
        if let authError = authResponseFromOutcome(authOutcome) {
            let rejectionDetail = SelectionDetail(
                variant: nil, reason: "authentication failed", callNumber: nil,
                rejection: authRejection(authOutcome))
            logger.warning("Auth failed for \(req.method) \(req.url.path)")
            return HandlingOutcome(
                response: authError,
                selection: rejectionDetail)
        }

        // Request validation
        let requestContext = RequestContext(
            queryParameters: facts.query,
            headers: requestHeaders,
            cookies: extractCookies(from: req),
            hasBody: (req.body.data?.count ?? 0) > 0,
            contentType: req.headers.first(name: .contentType),
            credentialNames: credentialNames.current
        )
        if let validationError = requestValidator.validate(endpoint: endpoint, context: requestContext) {
            let rejectionDetail = SelectionDetail(
                variant: nil, reason: validationError.code.rawValue, callNumber: nil,
                rejection: RequestRejection(
                    kind: .requestRule, code: validationError.code.rawValue, message: validationError.message))
            let errorResponse = ErrorResponse(
                error: validationError.message,
                code: validationError.code.rawValue,
                detail: "\(endpoint.key.method.rawValue) \(endpoint.key.path)"
            )
            return HandlingOutcome(
                response: Response(
                    status: HTTPResponse.Status(mockCode: Int(validationError.statusCode.code)),
                    headers: [.contentType: "application/json"],
                    body: .init(data: errorResponse.jsonData())
                ),
                selection: rejectionDetail)
        }

        // Variant selection
        let endpointKeyString = endpoint.stateKey
        let callNumber: Int
        let adminOverride: String?
        if let runtime = store as? InMemoryMockStore {
            let context = await runtime.beginRequest(for: endpointKeyString)
            callNumber = context.count
            adminOverride = context.override
        } else {
            callNumber = await store.incrementCallCount(for: endpointKeyString)
            adminOverride = await store.activeVariantOverride(for: endpointKeyString)
        }

        if endpoint.strictCallCount, endpoint.variants.contains(where: { $0.callCount != nil }) {
            let hasExactMatch = endpoint.variants.contains { $0.callCount == callNumber }
            if !hasExactMatch {
                let rejectionDetail = SelectionDetail(
                    variant: nil, reason: "call count exceeded", callNumber: callNumber,
                    rejection: RequestRejection(
                        kind: .callCount, code: "call_count_exceeded",
                        message: "Call #\(callNumber) has no variant with a matching call_count"))
                logger.warning("Call count exceeded for \(endpointKeyString): call #\(callNumber)")
                let configuredCounts =
                    endpoint.variants.compactMap(\.callCount).sorted().map(String.init).joined(separator: ", ")
                let errorResponse = ErrorResponse(
                    error: "Call count exceeded for \(endpointKeyString)",
                    code: "call_count_exceeded",
                    detail:
                        "Call #\(callNumber). No variant configured for this call number. "
                        + "Configured call_count values: [\(configuredCounts)]",
                    hint:
                        "Increase call_count coverage on a variant, or set strict_call_count: false "
                        + "to fall back to normal selection."
                )
                return HandlingOutcome(
                    response: Response(
                        status: .conflict,
                        headers: [.contentType: "application/json"],
                        body: .init(data: errorResponse.jsonData())
                    ),
                    selection: rejectionDetail)
            }
        }

        let variantName = resolveVariantName(
            header: req.headers.first(name: .xMockVariant),
            adminOverride: adminOverride,
            configOverride: config?.variantOverride(for: endpointKeyString)
        )
        logger.debug("Variant selection for \(endpointKeyString): requested=\(variantName ?? "default")")

        guard
            let selected = selectVariant(
                endpoint: endpoint, named: variantName, req: req, facts: facts, callNumber: callNumber)
        else {
            let rejectionDetail = SelectionDetail(
                variant: nil, reason: "no eligible variant", callNumber: callNumber,
                rejection: RequestRejection(
                    kind: .noVariant, code: "variant_not_found",
                    message: variantName.map { "No eligible variant named '\($0)'" } ?? "No eligible variant"))
            let availableNames = endpoint.variants.map(\.name).joined(separator: ", ")
            let requestedInfo: String
            if let variantName {
                requestedInfo = "Requested variant: '\(variantName)'"
            } else {
                requestedInfo = "No specific variant requested"
            }
            let acceptHeader = req.headers.first(name: .accept)
            let acceptInfo = acceptHeader.map { ", Accept: \($0)" } ?? ""
            let errorResponse = ErrorResponse(
                error: "No response variant available for \(endpointKeyString)",
                code: "variant_not_found",
                detail: "\(requestedInfo)\(acceptInfo). Available variants: [\(availableNames)]",
                hint: "Use X-Mock-Variant header or PUT /_admin/endpoints/:method/**/variant to select a variant"
            )
            let hasUnmatchedAccept = variantName == nil && req.headers.first(name: .accept) != nil
            let status: HTTPResponse.Status = hasUnmatchedAccept ? .notAcceptable : .notFound
            return HandlingOutcome(
                response: Response(
                    status: status,
                    headers: [.contentType: "application/json"],
                    body: .init(data: errorResponse.jsonData())
                ),
                selection: rejectionDetail)
        }

        let variant = selected.variant
        let source: String
        if let variantName, !variant.matchesIdentifier(variantName) {
            let isCallScoped = endpoint.variants.contains { $0.matchesIdentifier(variantName) && $0.callCount != nil }
            source = selected.reason + (isCallScoped ? " (override is call_count-scoped)" : " (unknown override)")
        } else if req.headers.first(name: .xMockVariant) != nil {
            source = "request header"
        } else if adminOverride != nil {
            source = "runtime override"
        } else if variantName != nil {
            source = "configuration override"
        } else {
            source = selected.reason
        }
        let selection = SelectionDetail(variant: variant.name, reason: source, callNumber: callNumber)

        if let packetLossResponse = simulatedPacketLossResponse(for: endpoint) {
            logger.info("Simulated packet loss for \(endpointKeyString)")
            return HandlingOutcome(response: packetLossResponse, selection: selection)
        }

        // Apply delay
        let delay = effectiveDelay(for: endpoint, variant: variant, endpointKeyString: endpointKeyString)
        if let delay, delay > 0 {
            logger.debug("Applying \(delay)s delay for \(endpointKeyString)")
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }

        // Build response
        var headers = HTTPFields()
        for (name, value) in variant.headers {
            headers.add(name: name, value: value)
        }

        let responseData =
            variant.containsBaseURLToken
            ? variant.body.map {
                Self.substituteBaseURL(
                    in: $0, baseURL: Self.baseURL(for: req, fallbackAuthority: fallbackAuthority))
            } : variant.body
        let body: Response.Body
        if let stream = variant.stream {
            try stream.validate()
            let data = responseData ?? Data()
            // Length unknown up front: the response is chunked, and a simulated disconnect throws
            // out of the stream so the connection closes without a terminating chunk.
            body = .init(stream: { writer in
                try await stream.deliver(data) { chunk in
                    try await writer.write(chunk)
                }
            })
        } else if let data = responseData {
            body = .init(data: data)
        } else {
            body = .empty
        }

        // Access-log line at .info — the only way to answer "did the app actually call this
        // endpoint, and which variant did it get?" from outside the process. An unmatched
        // request already logs at .warning (handleNotFound above); a matched one was previously
        // silent unless --log-level debug unlocked the finer-grained lines above.
        logger.info(
            "\(req.method) \(path) → \(variant.statusCode.code) (endpoint=\(endpointKeyString) variant=\(variant.name))"
        )
        return HandlingOutcome(
            response: Response(
                status: HTTPResponse.Status(mockCode: Int(variant.statusCode.code)),
                headers: headers,
                body: body
            ),
            selection: selection)
    }

    private func authResponseFromOutcome(_ outcome: AuthOutcome) -> Response? {
        switch outcome {
        case .allowed:
            return nil
        case .unauthorized(let message, let challenge):
            return authErrorResponse(status: .unauthorized, message: message, wwwAuthenticate: challenge)
        case .forbidden(let message, let challenge):
            return authErrorResponse(status: .forbidden, message: message, wwwAuthenticate: challenge)
        }
    }

    private func authRejection(_ outcome: AuthOutcome) -> RequestRejection? {
        switch outcome {
        case .allowed:
            return nil
        case .unauthorized(let message, _):
            return RequestRejection(kind: .auth, code: "unauthorized", message: message)
        case .forbidden(let message, _):
            return RequestRejection(kind: .auth, code: "forbidden", message: message)
        }
    }

    private func authErrorResponse(
        status: HTTPResponse.Status, message: String, wwwAuthenticate: String?
    ) -> Response {
        var headers: HTTPFields = [.contentType: "application/json"]
        if let wwwAuthenticate {
            headers.append(HTTPField(name: .wwwAuthenticate, value: wwwAuthenticate))
        }
        let code = status == .forbidden ? "forbidden" : "unauthorized"
        let errorResponse = ErrorResponse(error: message, code: code)
        return Response(
            status: status,
            headers: headers,
            body: .init(data: errorResponse.jsonData())
        )
    }

    private func resolveVariantName(header: String?, adminOverride: String?, configOverride: String?) -> String? {
        header ?? adminOverride ?? configOverride
    }

    private func selectVariant(
        endpoint: Endpoint, named name: String?, req: Request, facts: RequestFacts, callNumber: Int
    ) -> (variant: ResponseVariant, reason: String)? {
        // Selection runs over tiers, most specific first: variants scoped to this call number, then
        // unscoped variants. A `call_count: N` variant therefore wins call N over an unscoped
        // default, and later calls fall back to normal selection. When neither tier exists
        // (call_count exhausted, e.g. call 3 when only call_count 1/2 are defined), every variant is
        // one tier. call_count is a preference, not a hard requirement, unless strict_call_count
        // already rejected the request.
        let scoped = endpoint.variants.filter { $0.callCount == callNumber }
        let unscoped = endpoint.variants.filter { $0.callCount == nil }
        let tiers =
            scoped.isEmpty && unscoped.isEmpty ? [endpoint.variants] : [scoped, unscoped].filter { !$0.isEmpty }

        // A named variant (header, runtime or configuration override) is looked for in the first
        // tier that contains it, so naming a call_count variant applies it on its call only.
        if let name {
            for tier in tiers where tier.contains(where: { $0.matchesIdentifier(name) }) {
                if let selected = selectVariant(in: tier, named: name, negotiate: false, req: req, facts: facts) {
                    return selected
                }
            }
        }
        // Without a usable name, fall back to normal selection. An override that names an unknown or
        // out-of-call variant skips content negotiation, as it always has.
        for tier in tiers {
            if let selected = selectVariant(in: tier, named: nil, negotiate: name == nil, req: req, facts: facts) {
                return selected
            }
        }
        return nil
    }

    private func selectVariant(
        in variants: [ResponseVariant], named name: String?, negotiate: Bool, req: Request, facts: RequestFacts
    ) -> (variant: ResponseVariant, reason: String)? {
        let primaryCandidates = name.map { name in variants.filter { $0.matchesIdentifier(name) } } ?? variants

        if let constrained = primaryCandidates.first(where: {
            $0.requestMatch != nil && variantMatches($0, req: req, facts: facts)
        }
        ) {
            return (constrained, "request match")
        }

        if negotiate, let accept = req.headers.first(name: .accept) {
            let unconstrained = primaryCandidates.filter { $0.requestMatch == nil }
            return bestVariantForAccept(candidates: unconstrained, acceptTypes: parseAcceptHeader(accept))
                .map { ($0, "content negotiation") }
        }

        if let name {
            return primaryCandidates.first(where: { variantMatches($0, req: req, facts: facts) }).map {
                ($0, "named variant: \(name)")
            }
        }
        if let declared = variants.first(where: { $0.isDefault && variantMatches($0, req: req, facts: facts) }) {
            return (declared, "declared default")
        }
        return variants.first(where: { variantMatches($0, req: req, facts: facts) }).map { ($0, "declaration order") }
    }

    // MARK: - Content Negotiation

    /// Parsed Accept header entry with quality factor.
    private struct AcceptEntry {
        let mediaType: String  // e.g. "application/json", "text/*", "*/*"
        let quality: Double  // 0.0–1.0 (default 1.0)
    }

    /// Parses an Accept header into media ranges and quality factors.
    private func parseAcceptHeader(_ header: String) -> [AcceptEntry] {
        header.split(separator: ",").compactMap { part in
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            let segments = trimmed.split(separator: ";").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard let mediaType = segments.first else { return nil }
            var quality = 1.0
            for segment in segments.dropFirst() {
                if segment.lowercased().hasPrefix("q=") {
                    guard let q = Double(segment.dropFirst(2)), (0...1).contains(q) else { return nil }
                    quality = q
                }
            }
            return AcceptEntry(mediaType: mediaType.lowercased(), quality: quality)
        }
    }

    /// Returns the best variant matching the Accept preference list.
    private func bestVariantForAccept(candidates: [ResponseVariant], acceptTypes: [AcceptEntry]) -> ResponseVariant? {
        var bestMatch: (variant: ResponseVariant, quality: Double)?
        for variant in candidates {
            // A variant with no body, or no declared Content-Type, has no representation to
            // negotiate: it is acceptable under any media range the client didn't exclude (q=0).
            // Without this a 204 answers `Accept: text/html` with a spurious 406.
            let variantType = variant.contentType?.lowercased()
            let matches = acceptTypes.compactMap { accept -> (specificity: Int, quality: Double)? in
                guard let variantType, variant.body != nil else { return (0, accept.quality) }
                guard mediaTypeMatches(variantType, accept: accept.mediaType) else { return nil }
                return (mediaTypeSpecificity(accept.mediaType), accept.quality)
            }
            guard
                let effective = matches.max(by: {
                    $0.specificity == $1.specificity ? $0.quality < $1.quality : $0.specificity < $1.specificity
                }), effective.quality > 0
            else {
                continue
            }
            // Ties go to the endpoint's declared default. Without this, two variants sharing a
            // Content-Type (the common case — a success and an error both `application/json`)
            // are separated only by declaration order under a generic `Accept: */*`, which
            // silently ignores `default: true` for essentially every real HTTP client.
            let better = effective.quality > (bestMatch?.quality ?? 0)
            let tiedButDefault =
                bestMatch.map { effective.quality == $0.quality && variant.isDefault && !$0.variant.isDefault }
                ?? false
            if bestMatch == nil || better || tiedButDefault {
                bestMatch = (variant, effective.quality)
            }
        }
        return bestMatch?.variant
    }

    private func mediaTypeSpecificity(_ mediaType: String) -> Int {
        if mediaType == "*/*" { return 0 }
        return mediaType.hasSuffix("/*") ? 1 : 2
    }

    /// Checks if a variant's content type matches an Accept entry (supports wildcards).
    private func mediaTypeMatches(_ variantType: String, accept: String) -> Bool {
        if accept == "*/*" { return true }
        if variantType == accept { return true }

        let acceptParts = accept.split(separator: "/", maxSplits: 1).map(String.init)
        let variantParts =
            variantType.split(separator: ";").first.map {
                $0.trimmingCharacters(in: .whitespaces)
            }?.split(separator: "/", maxSplits: 1).map(String.init) ?? []

        guard acceptParts.count == 2, variantParts.count == 2 else { return false }

        if acceptParts[1] == "*" {
            return acceptParts[0] == variantParts[0]
        }

        return acceptParts[0] == variantParts[0] && acceptParts[1] == variantParts[1]
    }

    private func variantMatches(_ variant: ResponseVariant, req: Request, facts: RequestFacts) -> Bool {
        guard let match = variant.requestMatch else { return true }

        for (name, expected) in match.query {
            guard facts.query[name] == expected else { return false }
        }

        for (name, expected) in match.headers {
            guard req.headers.first(name: name) == expected else { return false }
        }

        if let snippet = match.bodyContains {
            guard let bodyString = requestBodyString(req),
                bodyString.contains(snippet)
            else {
                return false
            }
        }

        if !match.addons.isEmpty {
            guard addons.matches(match.addons, facts: facts.addons) else {
                return false
            }
        }

        return true
    }

    private func capturedHeaders(_ req: Request) -> [CapturedHeader]? {
        guard captureRequestHeaders else { return nil }
        let names = credentialNames.current
        return req.headers.map {
            CapturedHeader.capture(name: $0.name.rawName, value: $0.value, credentialNames: names)
        }
    }

    private func capturedQuery(_ req: Request) -> [CapturedQueryParameter]? {
        guard captureRequestQuery else { return nil }
        return CapturedQueryParameter.captureAll(req.url.query, credentialNames: credentialNames.current)
    }

    private func capturedBody(_ req: Request) -> CapturedBody? {
        guard requestBodyCaptureLimit > 0, let buffer = req.body.data, buffer.count > 0 else { return nil }
        return CapturedBody.capture(
            buffer, limit: requestBodyCaptureLimit, contentType: req.headers.first(name: .contentType),
            credentialNames: credentialNames.current)
    }

    // MARK: - Response templating

    private static let baseURLToken = ResponseVariant.baseURLToken

    /// The URL the client used to reach this server — scheme and host as the client sees them,
    /// so an Android emulator calling `10.0.2.2:8080` gets `http://10.0.2.2:8080` back. Honors
    /// `X-Forwarded-Proto`/`X-Forwarded-Host` for servers behind a proxy.
    ///
    /// Vapor 5.0.0-beta.4 does not hand the request authority to handlers, so on a real socket
    /// `Host` is absent and the address the connection reached stands in for it. That is right
    /// for a simulator or a device on the same network, and wrong where the client's address
    /// for the server is translated on the way, as with a Docker port mapping or the emulator's
    /// `10.0.2.2`; such a client has to send `X-Forwarded-Host` until Vapor exposes the authority.
    static func baseURL(for req: Request, fallbackAuthority: String) -> String {
        let scheme = req.headers.first(name: .xForwardedProto) ?? "http"
        let host =
            req.headers.first(name: .xForwardedHost) ?? req.headers.first(name: "Host")
            ?? localAuthority(of: req) ?? fallbackAuthority
        return "\(scheme)://\(host)"
    }

    /// The address the client's connection reached, as `host:port`.
    private static func localAuthority(of req: Request) -> String? {
        guard let address = req.localAddress, let host = address.host, let port = address.port else { return nil }
        return address.kind == .ipv6 ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    /// Replaces every `{{baseURL}}` in a response body. Bodies without the token are returned
    /// unchanged, byte for byte.
    static func substituteBaseURL(in data: Data, baseURL: String) -> Data {
        guard data.range(of: baseURLToken) != nil else { return data }
        let replacement = Data(baseURL.utf8)
        var result = Data()
        var searchStart = data.startIndex
        while let range = data.range(of: baseURLToken, in: searchStart..<data.endIndex) {
            result.append(data[searchStart..<range.lowerBound])
            result.append(replacement)
            searchStart = range.upperBound
        }
        result.append(data[searchStart..<data.endIndex])
        return result
    }

    // MARK: - Add-ons

    /// Derives the per-request values once. Vapor 5 requests are values with no storage to cache
    /// them on, so they are passed to everything that reads them.
    private func requestFacts(for req: Request) async -> RequestFacts {
        let query = Self.parseQueryParameters(req.url.query)
        let headers = extractHeaders(from: req)
        guard !addons.isEmpty else { return RequestFacts(query: query, headers: headers, addons: AddonFacts()) }
        let facts = await addons.facts(
            for: AddonRequest(
                method: req.method.rawValue, path: req.url.path, query: query,
                headers: headers, sessionID: req.headers.first(name: .xMockSession)))
        logger.debug("Add-on facts for \(req.method) \(req.url.path): \(facts.values.keys.sorted())")
        return RequestFacts(query: query, headers: headers, addons: facts)
    }

    private func traceAnnotations(_ facts: AddonFacts) -> [String: [String: String]]? {
        let annotations = addons.traceAnnotations(facts: facts)
        return annotations.isEmpty ? nil : annotations
    }

    private func requestBodyString(_ req: Request) -> String? {
        req.body.data.flatMap { String(data: $0, encoding: .utf8) }
    }

    static func parseQueryParameters(_ query: String?) -> [String: String] {
        guard let queryString = query else { return [:] }
        var params: [String: String] = [:]
        for pair in queryString.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                let name = decodeQueryComponent(parts[0])
                let value = decodeQueryComponent(parts[1])
                params[name] = value
            } else if parts.count == 1 {
                let name = decodeQueryComponent(parts[0])
                params[name] = ""
            }
        }
        return params
    }

    private static func decodeQueryComponent(_ component: Substring) -> String {
        let formEncoded = String(component).replacingOccurrences(of: "+", with: " ")
        return formEncoded.removingPercentEncoding ?? formEncoded
    }

    private func extractHeaders(from req: Request) -> [String: String] {
        var headers: [String: String] = [:]
        for field in req.headers {
            headers[field.name.canonicalName] = field.value
        }
        return headers
    }

    private func extractCookies(from req: Request) -> [String: String] {
        var cookies: [String: String] = [:]
        for header in req.headers[values: .cookie] {
            for component in header.split(separator: ";") {
                let parts = component.split(separator: "=", maxSplits: 1).map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                guard let name = parts.first, !name.isEmpty else { continue }
                let value = parts.count > 1 ? parts[1] : ""
                cookies[name] = value
            }
        }
        return cookies
    }

    /// Upper bound for simulated delays. Caps misconfigured values that would otherwise
    /// hang requests indefinitely or overflow the nanosecond conversion in `Task.sleep`.
    private static let maxDelaySeconds: TimeInterval = 300

    private func effectiveDelay(
        for endpoint: Endpoint, variant: ResponseVariant, endpointKeyString: String
    ) -> TimeInterval? {
        let variantDelay = variant.delay ?? config?.effectiveDelay(for: endpointKeyString) ?? 0
        let network = endpoint.network
        let latency = TimeInterval((network?.latencyMs ?? 0)) / 1000.0
        let jitterMs = network?.jitterMs ?? 0
        let jitter = jitterMs > 0 ? TimeInterval(Int.random(in: -jitterMs...jitterMs)) / 1000.0 : 0
        let total = min(max(0, variantDelay + latency + jitter), Self.maxDelaySeconds)
        return total > 0 ? total : nil
    }

    private func simulatedPacketLossResponse(for endpoint: Endpoint) -> Response? {
        let percent = endpoint.network?.packetLossPercent ?? 0
        guard percent > 0 else { return nil }
        guard Double.random(in: 0..<100) < percent else { return nil }

        let errorResponse = ErrorResponse(
            error: "Simulated packet loss",
            code: "simulated_packet_loss",
            hint: "Reduce packet_loss_percent in the project network settings to disable this failure"
        )
        return Response(
            status: .serviceUnavailable,
            headers: [.contentType: "application/json"],
            body: .init(data: errorResponse.jsonData())
        )
    }

    // MARK: - GraphQL Resolution

    private func resolveGraphQL(method: HTTPMethodValue, path: String, req: Request) async throws -> Endpoint? {
        guard method.rawValue == "POST", let graphqlBody = parseGraphQLBody(req) else { return nil }
        let operationType = graphqlBody.inferOperationType()
        return await store.lookupGraphQL(
            method: method,
            path: path,
            operationName: graphqlBody.operationName,
            operationType: operationType,
            normalizedDocument: graphqlBody.normalizedDocument()
        )
    }

    /// Parses a GraphQL JSON request body: `{ "query": "...", "operationName": "...", "variables": {...} }`
    private func parseGraphQLBody(_ req: Request) -> GraphQLRequestBody? {
        guard let bodyData = req.body.data,
            let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
        else {
            return nil
        }
        // Must have a "query" field to be considered GraphQL
        guard let query = json["query"] as? String else { return nil }
        let operationName = json["operationName"] as? String
        return GraphQLRequestBody(query: query, operationName: operationName)
    }
}

/// Parsed GraphQL request body fields needed for operation matching.
struct GraphQLRequestBody {
    let query: String
    let operationName: String?

    /// Infers the operation type from the query string.
    func inferOperationType() -> EndpointOperation.OperationType? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("mutation") {
            return .mutation
        } else if trimmed.hasPrefix("subscription") {
            return .subscription
        } else if trimmed.hasPrefix("query") || trimmed.hasPrefix("{") {
            return .query
        }
        return nil
    }

    func normalizedDocument() -> String {
        EndpointOperation.normalizeDocument(query)
    }
}

private struct SelectionDetail: Sendable {
    let variant: String?
    let reason: String
    let callNumber: Int?
    var rejection: RequestRejection? = nil
}

/// A response together with how its variant was chosen, for the request history.
private struct HandlingOutcome: Sendable {
    let response: Response
    let selection: SelectionDetail?
}

/// Values derived from a request once and shared by validation, variant matching and history.
private struct RequestFacts: Sendable {
    let query: [String: String]
    /// Request headers keyed by lowercased name.
    let headers: [String: String]
    let addons: AddonFacts
}
