import Foundation
import Logging
import MoqAddonKit
import MoqAddons
import MoqCore

private let logger = Logger(label: "moqserver.format.ProjectValidator")

/// Validates a MoqProject against schema-level and semantic rules.
public struct ProjectValidator: ProjectValidating {
    /// Add-ons `addons:` and `request_match.addons` may name. Unknown ids are errors (a bundle
    /// must never silently lose behaviour on a server build that lacks one).
    let addonCatalog: AddonCatalog

    public init(addonCatalog: AddonCatalog = .builtIn) {
        self.addonCatalog = addonCatalog
    }

    public func validate(_ project: MoqProject) -> [ValidationDiagnostic] {
        logger.info("Validating project '\(project.manifest.name)'")
        var diagnostics: [ValidationDiagnostic] = []
        var seenEndpointReferenceNames: [String: String] = [:]
        var seenRoutes: [String: String] = [:]

        // Rule 1: project.yml must exist (already enforced by loader, but validate version)
        if project.manifest.version != MoqFormatRules.formatVersion {
            diagnostics.append(
                .init(
                    severity: .error,
                    message:
                        "Unsupported format version: \"\(project.manifest.version)\". Expected \"\(MoqFormatRules.formatVersion)\".",
                    file: "project.yml",
                    field: "version",
                    code: .unsupportedVersion
                ))
        }

        // Rule 2: endpoints/ should contain at least one endpoint. This is a semantic
        // requirement, not a structural one — ProjectLoader permits an empty endpoints/
        // directory so a work-in-progress project can be saved and reopened.
        if project.endpoints.isEmpty {
            diagnostics.append(
                .init(
                    severity: .error,
                    message: "No endpoint files found in endpoints/.",
                    code: .noEndpoints
                ))
        }

        // Rule 4: Endpoint IDs must be unique across the project
        var seenIds: [String: String] = [:]
        for endpoint in project.endpoints {
            let fileName = "endpoints/\(endpoint.id).yml"
            if let existing = seenIds[endpoint.id] {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Duplicate endpoint id \"\(endpoint.id)\" (also in \(existing)).",
                        file: fileName,
                        field: "id",
                        code: .duplicateEndpointID,
                        endpointID: endpoint.id
                    ))
            } else {
                seenIds[endpoint.id] = fileName
            }

            // Validate ID format
            if !MoqFormatRules.isValidEndpointID(endpoint.id) {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Endpoint id \"\(endpoint.id)\" must be lowercase alphanumeric with hyphens.",
                        file: fileName,
                        field: "id",
                        code: .invalidEndpointID,
                        endpointID: endpoint.id
                    ))
            }

            if endpoint.referenceName.isEmpty {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Endpoint reference_name is required.",
                        file: fileName,
                        field: "reference_name",
                        code: .missingReferenceName,
                        endpointID: endpoint.id
                    ))
            } else if !isValidReferenceName(endpoint.referenceName) {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message:
                            "Endpoint reference_name \"\(endpoint.referenceName)\" must start with a letter or underscore and contain only letters, numbers, or underscores.",
                        file: fileName,
                        field: "reference_name",
                        code: .invalidReferenceName,
                        endpointID: endpoint.id
                    ))
            } else if let existingReferenceNameFile = seenEndpointReferenceNames[endpoint.referenceName] {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message:
                            "Duplicate endpoint reference_name \"\(endpoint.referenceName)\" (also in \(existingReferenceNameFile)).",
                        file: fileName,
                        field: "reference_name",
                        code: .duplicateReferenceName,
                        endpointID: endpoint.id
                    ))
            } else {
                seenEndpointReferenceNames[endpoint.referenceName] = fileName
            }

            let normalizedPath = normalizePath(endpoint.path)

            // Rule 5: Reserved paths
            if MoqFormatRules.isReservedPath(normalizedPath) {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Path \"\(endpoint.path)\" is reserved and cannot be used by mock endpoints.",
                        file: fileName,
                        field: "path",
                        code: .reservedPath,
                        endpointID: endpoint.id
                    ))
            }

            if endpoint.operation == nil {
                let routeKey = "\(endpoint.method.uppercased()) \(routeTemplateKey(normalizedPath))"
                if let existing = seenRoutes[routeKey] {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message:
                                "Duplicate REST route \"\(endpoint.method.uppercased()) \(endpoint.path)\" (equivalent to route in \(existing)).",
                            file: fileName,
                            field: "path",
                            code: .duplicateRoute,
                            endpointID: endpoint.id
                        ))
                } else {
                    seenRoutes[routeKey] = fileName
                }
            }

            // Rule 6: At least one variant
            if endpoint.variants.isEmpty {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Endpoint must have at least one variant.",
                        file: fileName,
                        field: "variants",
                        code: .noVariants,
                        endpointID: endpoint.id
                    ))
            }

            // Rule 7: At most one default variant
            let defaultCount = endpoint.variants.filter { $0.isDefault == true }.count
            if defaultCount > 1 {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Only one variant may be marked as default (\(defaultCount) found).",
                        file: fileName,
                        field: "variants",
                        code: .multipleDefaultVariants,
                        endpointID: endpoint.id
                    ))
            }

            // Rule 7b: variants present but none marked default. Selection then falls back to
            // declaration order, so an error variant declared before the intended success
            // response silently shadows it under `Accept` content negotiation.
            if defaultCount == 0 && !endpoint.variants.isEmpty {
                diagnostics.append(
                    .init(
                        severity: .warning,
                        message:
                            "Endpoint has \(endpoint.variants.count) variant(s) but none is marked `default: true`. "
                            + "Selection falls back to declaration order, so a variant declared first can shadow the one you expect.",
                        file: fileName,
                        field: "variants",
                        code: .noDefaultVariant,
                        endpointID: endpoint.id
                    ))
            }

            // Per-variant validation
            var seenVariantNames: Set<String> = []
            var seenVariantReferenceNames: Set<String> = []
            var seenCallCounts: Set<Int> = []
            for (index, variant) in endpoint.variants.enumerated() {
                let variantField = "variants[\(index)]"

                if !(100...599).contains(variant.status) {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message: "Variant status must be between 100 and 599.",
                            file: fileName,
                            field: "\(variantField).status",
                            code: .invalidVariantStatus,
                            endpointID: endpoint.id,
                            variantName: variant.name
                        ))
                }

                for (header, value) in (variant.headers ?? [:]).sorted(by: { $0.key < $1.key })
                where ProjectToRuntimeConverter.isInvalidHeaderValue(value) {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message: "Header \(header) must not contain CR, LF or NUL.",
                            file: fileName,
                            field: "\(variantField).headers.\(header)",
                            code: .invalidHeaderValue,
                            endpointID: endpoint.id,
                            variantName: variant.name
                        ))
                }

                if let stream = variant.stream {
                    do { try stream.validate() } catch {
                        diagnostics.append(
                            .init(
                                severity: .error, message: "Invalid response stream configuration.",
                                file: fileName, field: "\(variantField).stream", code: .invalidStream,
                                endpointID: endpoint.id, variantName: variant.name
                            ))
                    }
                }
                if let delayMs = variant.delayMs, delayMs < 0 {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message: "Variant delay_ms must be non-negative.",
                            file: fileName,
                            field: "\(variantField).delay_ms",
                            code: .invalidDelay,
                            endpointID: endpoint.id,
                            variantName: variant.name
                        ))
                } else if let delayMs = variant.delayMs,
                    project.manifest.defaults.delayMs.addingReportingOverflow(delayMs).overflow
                {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message: "Combined default and variant delay_ms exceeds the supported integer range.",
                            file: fileName,
                            field: "\(variantField).delay_ms",
                            code: .delayOverflow,
                            endpointID: endpoint.id,
                            variantName: variant.name
                        ))
                }

                if let callCount = variant.callCount {
                    if callCount < 1 {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message: "Variant call_count must be at least 1.",
                                file: fileName,
                                field: "\(variantField).call_count",
                                code: .invalidCallCount,
                                endpointID: endpoint.id,
                                variantName: variant.name
                            ))
                    } else if !seenCallCounts.insert(callCount).inserted {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message: "Duplicate variant call_count \(callCount) on this endpoint.",
                                file: fileName,
                                field: "\(variantField).call_count",
                                code: .duplicateCallCount,
                                endpointID: endpoint.id,
                                variantName: variant.name
                            ))
                    }
                }

                // Variant name uniqueness. Compared case-insensitively to match ProjectStore's
                // upsert/remove matching — otherwise a hand-edited bundle with both "Success" and
                // "success" passes validation but the two can't be addressed independently.
                if !seenVariantNames.insert(variant.name.lowercased()).inserted {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message:
                                "Duplicate variant name \"\(variant.name)\" (names are compared case-insensitively).",
                            file: fileName,
                            field: "\(variantField).name",
                            code: .duplicateVariantName,
                            endpointID: endpoint.id,
                            variantName: variant.name
                        ))
                }

                if variant.referenceName.isEmpty {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message: "Variant reference_name is required.",
                            file: fileName,
                            field: "\(variantField).reference_name",
                            code: .missingVariantReferenceName,
                            endpointID: endpoint.id,
                            variantName: variant.name
                        ))
                } else if !isValidReferenceName(variant.referenceName) {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message:
                                "Variant reference_name \"\(variant.referenceName)\" must start with a letter or underscore and contain only letters, numbers, or underscores.",
                            file: fileName,
                            field: "\(variantField).reference_name",
                            code: .invalidVariantReferenceName,
                            endpointID: endpoint.id,
                            variantName: variant.name
                        ))
                } else if !seenVariantReferenceNames.insert(variant.referenceName).inserted {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message: "Duplicate variant reference_name \"\(variant.referenceName)\".",
                            file: fileName,
                            field: "\(variantField).reference_name",
                            code: .duplicateVariantReferenceName,
                            endpointID: endpoint.id,
                            variantName: variant.name
                        ))
                }

                if let requestMatch = variant.requestMatch {
                    if requestMatch.query.keys.contains(where: { $0.isEmpty }) {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message: "Variant request_match query names must not be blank.",
                                file: fileName,
                                field: "\(variantField).request_match.query",
                                code: .blankRequestMatchQueryName,
                                endpointID: endpoint.id,
                                variantName: variant.name
                            ))
                    }

                    if requestMatch.headers.keys.contains(where: { $0.isEmpty }) {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message: "Variant request_match header names must not be blank.",
                                file: fileName,
                                field: "\(variantField).request_match.headers",
                                code: .blankRequestMatchHeaderName,
                                endpointID: endpoint.id,
                                variantName: variant.name
                            ))
                    }

                    if requestMatch.isEmpty {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message: "Variant request_match must define query, headers, body_contains, or addons.",
                                file: fileName,
                                field: "\(variantField).request_match",
                                code: .emptyRequestMatch,
                                endpointID: endpoint.id,
                                variantName: variant.name
                            ))
                    }
                }

                // Rule 8: body and body_file are mutually exclusive
                if variant.body != nil && variant.bodyFile != nil {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message:
                                "Variant \"\(variant.name)\" defines both body and body_file. Only one is allowed.",
                            file: fileName,
                            field: variantField,
                            code: .bodyAndBodyFile,
                            endpointID: endpoint.id,
                            variantName: variant.name
                        ))
                }

                // Rule 8b: body_encoding describes an inline string body, and nothing else.
                // Content-Type says what the bytes mean; body_encoding says how they are written
                // in the document, so it is meaningless without an inline body to describe.
                if let encoding = variant.bodyEncoding {
                    let encodingField = "\(variantField).body_encoding"
                    if variant.bodyFile != nil {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message:
                                    "Variant \"\(variant.name)\" sets body_encoding with body_file. "
                                    + "Fixture bytes are already in final form on disk.",
                                file: fileName,
                                field: encodingField,
                                code: .bodyEncodingOnBodyFile,
                                endpointID: endpoint.id,
                                variantName: variant.name
                            ))
                    } else if let body = variant.body {
                        do {
                            _ = try InlineBody.resolve(body, encoding: encoding)
                        } catch InlineBodyError.encodingRequiresStringBody {
                            diagnostics.append(
                                .init(
                                    severity: .error,
                                    message:
                                        "Variant \"\(variant.name)\" sets body_encoding \"\(encoding.rawValue)\", "
                                        + "which requires body to be a string.",
                                    file: fileName,
                                    field: encodingField,
                                    code: .bodyEncodingRequiresString,
                                    endpointID: endpoint.id,
                                    variantName: variant.name
                                ))
                        } catch {
                            diagnostics.append(
                                .init(
                                    severity: .error,
                                    message: "Variant \"\(variant.name)\" body is not valid base64.",
                                    file: fileName,
                                    field: "\(variantField).body",
                                    code: .invalidBase64Body,
                                    endpointID: endpoint.id,
                                    variantName: variant.name
                                ))
                        }
                    } else {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message:
                                    "Variant \"\(variant.name)\" sets body_encoding without a body.",
                                file: fileName,
                                field: encodingField,
                                code: .bodyEncodingWithoutBody,
                                endpointID: endpoint.id,
                                variantName: variant.name
                            ))
                    }
                }

                // Rule 9: body_file must point to fixtures/
                if let bodyFile = variant.bodyFile {
                    if !bodyFile.hasPrefix("fixtures/") {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message: "body_file \"\(bodyFile)\" must start with \"fixtures/\".",
                                file: fileName,
                                field: "\(variantField).body_file",
                                code: .bodyFileMissingPrefix,
                                endpointID: endpoint.id,
                                variantName: variant.name
                            ))
                    } else if let fixtureURL = FixturePathResolver.resolve(
                        bodyFile: bodyFile,
                        projectPath: project.projectPath
                    ) {
                        var isDirectory: ObjCBool = false
                        if !FileManager.default.fileExists(atPath: fixtureURL.path, isDirectory: &isDirectory)
                            || isDirectory.boolValue
                        {
                            diagnostics.append(
                                .init(
                                    severity: .error,
                                    message: "Fixture file not found: \(bodyFile)",
                                    file: fileName,
                                    field: "\(variantField).body_file",
                                    code: .bodyFileNotFound,
                                    endpointID: endpoint.id,
                                    variantName: variant.name
                                ))
                        }
                    } else {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message: "body_file must resolve to a file inside the project's fixtures directory.",
                                file: fileName,
                                field: "\(variantField).body_file",
                                code: .bodyFileOutsideFixtures,
                                endpointID: endpoint.id,
                                variantName: variant.name
                            ))
                    }

                    // Reject path traversal
                    if bodyFile.contains("..") {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message: "body_file must not contain path traversal (..).",
                                file: fileName,
                                field: "\(variantField).body_file",
                                code: .bodyFilePathTraversal,
                                endpointID: endpoint.id,
                                variantName: variant.name
                            ))
                    }
                }
            }

            // Rule 9b: strict_call_count without any call_count-tagged variant can never reject
            // anything, which is almost certainly a mistake.
            if endpoint.strictCallCount == true, !endpoint.variants.contains(where: { $0.callCount != nil }) {
                diagnostics.append(
                    .init(
                        severity: .warning,
                        message:
                            "strict_call_count is true but no variant defines call_count, so it can never reject a call.",
                        file: fileName,
                        field: "strict_call_count",
                        code: .strictCallCountWithoutCallCount,
                        endpointID: endpoint.id
                    ))
            }

            // Rule 10: auth.type validation
            if let auth = endpoint.auth {
                diagnostics.append(
                    contentsOf: validateAuth(auth, file: fileName, field: "auth", endpointID: endpoint.id))
            }

            diagnostics.append(
                contentsOf: validateNetwork(
                    endpoint.network, file: fileName, field: "network", endpointID: endpoint.id))

            if let rules = endpoint.requestRules {
                diagnostics.append(
                    contentsOf: validateRulePatterns(
                        [("headers", rules.headers), ("query_params", rules.queryParams), ("cookies", rules.cookies)],
                        file: fileName, fieldPrefix: "request_rules", endpointID: endpoint.id))
                // A blank entry matches no Content-Type, so every request with a body would get 415.
                for (index, contentType) in (rules.acceptedContentTypes ?? []).enumerated()
                where contentType.trimmingCharacters(in: .whitespaces).isEmpty {
                    diagnostics.append(
                        .init(
                            severity: .error, message: "Accepted content types must not be blank.", file: fileName,
                            field: "request_rules.accepted_content_types[\(index)]", code: .blankAcceptedContentType,
                            endpointID: endpoint.id))
                }
            }

            // Rule 12: verify_cookies must be boolean (enforced by Codable, but check presence)
            // (Handled automatically by Codable decoding)

            // Rules 13-15: GraphQL validation
            if endpoint.path == "/graphql" || endpoint.operation != nil {
                diagnostics.append(contentsOf: validateGraphQL(endpoint, fileName: fileName))
            }

            // Validate HTTP method
            if !MoqFormatRules.isSupportedMethod(endpoint.method) {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Invalid HTTP method: \"\(endpoint.method)\".",
                        file: fileName,
                        field: "method",
                        code: .invalidMethod,
                        endpointID: endpoint.id
                    ))
            }

            // Path must start with /
            if !endpoint.path.hasPrefix("/") {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Path must start with \"/\".",
                        file: fileName,
                        field: "path",
                        code: .invalidPathPrefix,
                        endpointID: endpoint.id
                    ))
            }
        }

        diagnostics.append(contentsOf: validateAddons(project))
        diagnostics.append(contentsOf: validateRedact(project.manifest.redact))
        diagnostics.append(contentsOf: validateScenarios(project))
        diagnostics.append(contentsOf: validateVariables(project))
        diagnostics.append(
            contentsOf: validateRulePatterns(
                [("required_headers", project.manifest.globalRules?.requiredHeaders)],
                file: "project.yml", fieldPrefix: "global_rules", endpointID: nil))

        // Validate project-level auth
        diagnostics.append(
            contentsOf: validateAuth(
                project.manifest.defaults.auth,
                file: "project.yml",
                field: "defaults.auth"
            ))
        diagnostics.append(
            contentsOf: validateNetwork(
                project.manifest.defaults.network,
                file: "project.yml",
                field: "defaults.network"
            ))
        if project.manifest.defaults.delayMs < 0 {
            diagnostics.append(
                .init(
                    severity: .error,
                    message: "Default delay_ms must be non-negative.",
                    file: "project.yml",
                    field: "defaults.delay_ms",
                    code: .invalidDefaultDelay
                ))
        }

        let errors = diagnostics.filter { $0.severity == .error }
        let warnings = diagnostics.filter { $0.severity == .warning }
        logger.info("Validation complete: \(errors.count) error(s), \(warnings.count) warning(s)")

        return diagnostics
    }

    // MARK: - Rule Validation

    /// Match types that compare the request's value with `match`. Without a `match` there is
    /// nothing to compare, so `RuleEvaluator` only checks presence, and only for a required rule.
    private static let valueComparisonMatchTypes: Set<MatchType> = [
        .equalTo, .notEqualTo, .contains, .notContains, .beginsWith, .endsWith, .gt, .gte, .lt, .lte,
    ]

    /// A `matches_regex` pattern that doesn't compile would reject every request with a 400, so
    /// it is a load-time error instead. A comparison that is not required and has no value to
    /// compare against enforces nothing, which is almost never what the author meant, so it is a
    /// warning.
    private func validateRulePatterns(
        _ groups: [(field: String, rules: [RuleMatcher]?)], file: String, fieldPrefix: String, endpointID: String?
    ) -> [ValidationDiagnostic] {
        var diagnostics: [ValidationDiagnostic] = []
        for group in groups {
            // A blank name matches no request value, so a required blank rule rejects every request.
            for (index, rule) in (group.rules ?? []).enumerated()
            where rule.name.trimmingCharacters(in: .whitespaces).isEmpty {
                diagnostics.append(
                    .init(
                        severity: .error, message: "Rule names in \(fieldPrefix).\(group.field) must not be blank.",
                        file: file, field: "\(fieldPrefix).\(group.field)[\(index)].name", code: .blankRuleName,
                        endpointID: endpointID))
            }
            for (index, rule) in (group.rules ?? []).enumerated() {
                guard let matchType = rule.matchType, rule.match == nil, rule.required != true,
                    Self.valueComparisonMatchTypes.contains(matchType)
                else { continue }
                diagnostics.append(
                    .init(
                        severity: .warning,
                        message:
                            "Rule \"\(rule.name)\" uses match_type \(matchType.rawValue) with no match value and is not "
                            + "required, so it accepts any request. Set match, or set required: true to require the value.",
                        file: file, field: "\(fieldPrefix).\(group.field)[\(index)].match",
                        code: .ruleWithoutMatchValue, endpointID: endpointID))
            }
            for (index, rule) in (group.rules ?? []).enumerated() where rule.matchType == .matchesRegex {
                let field = "\(fieldPrefix).\(group.field)[\(index)].match"
                guard let pattern = rule.match else {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message: "Rule \"\(rule.name)\" uses match_type matches_regex but has no match pattern.",
                            file: file, field: field, code: .invalidRegex, endpointID: endpointID))
                    continue
                }
                do {
                    _ = try NSRegularExpression(pattern: pattern)
                } catch {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message: "Rule \"\(rule.name)\" has an invalid regular expression: \(pattern)",
                            file: file, field: field, code: .invalidRegex, endpointID: endpointID))
                }
            }
        }
        return diagnostics
    }

    // MARK: - Scenario Validation

    private func validateScenarios(_ project: MoqProject) -> [ValidationDiagnostic] {
        guard let scenarios = project.manifest.scenarios else { return [] }
        var diagnostics: [ValidationDiagnostic] = []
        if scenarios.count > MoqFormatRules.maxScenarios {
            diagnostics.append(
                .init(
                    severity: .error, message: "At most \(MoqFormatRules.maxScenarios) scenarios are allowed.",
                    file: "project.yml", field: "scenarios", code: .invalidScenario))
        }
        let endpointsByID = Dictionary(project.endpoints.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (name, scenario) in scenarios.sorted(by: { $0.key < $1.key }) {
            let field = "scenarios.\(name)"
            if name.trimmingCharacters(in: .whitespaces).isEmpty || name.count > MoqFormatRules.maxScenarioNameLength {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Scenario names must be 1–\(MoqFormatRules.maxScenarioNameLength) characters.",
                        file: "project.yml", field: field, code: .invalidScenario))
            }
            if scenario.variants.isEmpty {
                diagnostics.append(
                    .init(
                        severity: .error, message: "Scenario \"\(name)\" must select at least one variant.",
                        file: "project.yml", field: "\(field).variants", code: .invalidScenario))
            }
            for (endpointID, variantName) in scenario.variants.sorted(by: { $0.key < $1.key }) {
                let variantField = "\(field).variants.\(endpointID)"
                guard let endpoint = endpointsByID[endpointID] else {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message: "Scenario \"\(name)\" references unknown endpoint id \"\(endpointID)\".",
                            file: "project.yml", field: variantField, code: .scenarioUnknownEndpoint))
                    continue
                }
                // GraphQL operations are addressable too: each has its own state key
                // (`POST /graphql#<operation>`), so a scenario can select per operation.
                if !endpoint.variants.contains(where: {
                    $0.name == variantName || $0.referenceName == variantName
                }) {
                    let available = endpoint.variants.map(\.name).joined(separator: ", ")
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message:
                                "Scenario \"\(name)\" selects unknown variant \"\(variantName)\" on \"\(endpointID)\". "
                                + "Available: \(available).",
                            file: "project.yml", field: variantField, code: .scenarioUnknownVariant,
                            endpointID: endpointID))
                }
            }
        }
        return diagnostics
    }

    // MARK: - Variable Validation

    /// Declared names and values, then the references wherever the server renders: every response
    /// header value and every body served as text. A reference to an undeclared name, and a
    /// declared name written with spaces inside the braces, are served as written, so they are
    /// warnings, not errors. So is a declared name nothing refers to.
    private func validateVariables(_ project: MoqProject) -> [ValidationDiagnostic] {
        var diagnostics: [ValidationDiagnostic] = []
        let declared = project.manifest.variables ?? [:]
        for (name, value) in declared.sorted(by: { $0.key < $1.key }) {
            let field = "variables.\(name)"
            if !ProjectVariables.isValidName(name) {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Variable name \"\(name)\" must match \(ProjectVariables.namePattern).",
                        file: "project.yml", field: field, code: .invalidVariableName))
            }
            if ProjectVariables.containsControlCharacter(value) {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "The value of variable \"\(name)\" must not contain control characters.",
                        file: "project.yml", field: field, code: .invalidVariableValue))
            }
        }

        let defaults = try? ProjectVariables.resolve(declared: declared, overrides: VariableOverrides())
        var usage = VariableUsage()
        for endpoint in project.endpoints {
            for (index, variant) in endpoint.variants.enumerated() {
                diagnostics += validateReferences(
                    in: variant, field: "variants[\(index)]", endpointID: endpoint.id, project: project,
                    defaults: defaults, usage: &usage)
            }
        }
        // A body that could not be read has its own error and may hold the missing reference.
        guard !usage.hasUnreadableBody else { return diagnostics }
        for name in declared.keys.sorted() where ProjectVariables.isValidName(name) && !usage.names.contains(name) {
            diagnostics.append(
                .init(
                    severity: .warning,
                    message: "Variable \"\(name)\" is declared, but no response header or text body refers to "
                        + "{{\(name)}}.",
                    file: "project.yml", field: "variables.\(name)", code: .unusedVariable))
        }
        return diagnostics
    }

    /// What the responses of a project refer to.
    private struct VariableUsage {
        /// Every name referred to, including a declared one written with spaces: that mistake has
        /// its own warning.
        var names: Set<String> = []
        var hasUnreadableBody = false
    }

    /// The reference warnings of one variant, adding what it refers to to `usage`.
    private func validateReferences(
        in variant: ProjectVariant, field variantField: String, endpointID: String, project: MoqProject,
        defaults: ResolvedVariables?, usage: inout VariableUsage
    ) -> [ValidationDiagnostic] {
        let declared = project.manifest.variables ?? [:]
        var diagnostics: [ValidationDiagnostic] = []

        func check(_ data: Data, location: String? = nil, field: String) {
            let place = location.map { " \($0)" } ?? ""
            func warn(_ code: DiagnosticCode, _ message: String) {
                diagnostics.append(
                    .init(
                        severity: .warning, message: message, file: "endpoints/\(endpointID).yml", field: field,
                        code: code, endpointID: endpointID, variantName: variant.name))
            }
            let references = ResponseTemplate.references(in: data)
            usage.names.formUnion(references)
            for name in references where declared[name] == nil {
                warn(
                    .undeclaredVariable,
                    "{{\(name)}}\(place) refers to a variable that is not declared under variables: "
                        + "in project.yml, so it is served as written.")
            }
            for name in ResponseTemplate.spacedReferences(in: data) where declared[name] != nil {
                usage.names.insert(name)
                warn(
                    .variableReferenceSpacing,
                    "{{ \(name) }}\(place) has spaces inside the braces, so it is served as written. "
                        + "Write {{\(name)}} to refer to the variable.")
            }
        }

        for (header, value) in (variant.headers ?? [:]).sorted(by: { $0.key < $1.key }) {
            check(Data(value.utf8), field: "\(variantField).headers.\(header)")
        }

        let headers = ProjectToRuntimeConverter.responseHeaders(variant, variables: defaults)
        let contentType = ProjectToRuntimeConverter.servedContentType(headers)
        guard ProjectToRuntimeConverter.rendersBody(contentType: contentType) else { return diagnostics }
        if let bodyFile = variant.bodyFile {
            let fixtureURL = FixturePathResolver.resolve(bodyFile: bodyFile, projectPath: project.projectPath)
            guard let fixtureURL, let data = try? Data(contentsOf: fixtureURL) else {
                usage.hasUnreadableBody = true
                return diagnostics
            }
            check(data, location: "in \(bodyFile)", field: "\(variantField).body_file")
        } else if let body = variant.body {
            guard let resolved = try? InlineBody.resolve(body, encoding: variant.bodyEncoding) else {
                usage.hasUnreadableBody = true
                return diagnostics
            }
            check(resolved.data, field: "\(variantField).body")
        }
        return diagnostics
    }

    // MARK: - Add-on Validation

    /// `redact:` names must be non-blank, and the protected headers can never be excepted.
    private func validateRedact(_ redact: ProjectRedaction?) -> [ValidationDiagnostic] {
        guard let redact else { return [] }
        var diagnostics: [ValidationDiagnostic] = []
        let lists: [(String, [String]?)] = [
            ("redact.headers", redact.headers), ("redact.query_parameters", redact.queryParameters),
            ("redact.except.headers", redact.except?.headers),
            ("redact.except.query_parameters", redact.except?.queryParameters),
        ]
        for (field, names) in lists {
            for (index, name) in (names ?? []).enumerated()
            where CredentialNames.normalize(name).isEmpty {
                diagnostics.append(
                    .init(
                        severity: .error, message: "A redact name must not be blank.", file: "project.yml",
                        field: "\(field)[\(index)]", code: .blankRedactName))
            }
        }
        for (index, name) in (redact.except?.headers ?? []).enumerated()
        where CredentialNames.protectedHeaders.contains(CredentialNames.normalize(name)) {
            diagnostics.append(
                .init(
                    severity: .error,
                    message: "\(name) is always redacted: Authorization, Proxy-Authorization, Cookie and Set-Cookie "
                        + "cannot be excepted.",
                    file: "project.yml", field: "redact.except.headers[\(index)]", code: .protectedRedactException))
        }
        return diagnostics
    }

    private func validateAddons(_ project: MoqProject) -> [ValidationDiagnostic] {
        var diagnostics: [ValidationDiagnostic] = []
        let enabled = project.manifest.addons ?? [:]

        for (id, config) in enabled.sorted(by: { $0.key < $1.key }) {
            let field = "addons.\(id)"
            guard MoqFormatRules.isValidAddonID(id) else {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Add-on id \"\(id)\" must be lowercase alphanumeric with hyphens.",
                        file: "project.yml", field: field, code: .invalidAddonID))
                continue
            }
            guard let addonType = addonCatalog.addonType(for: id) else {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "Unknown add-on \"\(id)\". Add-ons in this build: \(knownAddons).",
                        file: "project.yml", field: field, code: .unknownAddon))
                continue
            }
            for problem in addonType.validateConfig(config) {
                diagnostics.append(
                    .init(
                        severity: .error, message: problem.message, file: "project.yml",
                        field: problem.field.map { "\(field).\($0)" } ?? field, code: .invalidAddonConfig))
            }
        }

        for endpoint in project.endpoints {
            let fileName = "endpoints/\(endpoint.id).yml"
            for (index, variant) in endpoint.variants.enumerated() {
                guard let specs = variant.requestMatch?.addons else { continue }
                for (id, spec) in specs.sorted(by: { $0.key < $1.key }) {
                    let field = "variants[\(index)].request_match.addons.\(id)"
                    guard let addonType = addonCatalog.addonType(for: id) else {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message: "Unknown add-on \"\(id)\". Add-ons in this build: \(knownAddons).",
                                file: fileName, field: field, code: .unknownAddon, endpointID: endpoint.id,
                                variantName: variant.name))
                        continue
                    }
                    if enabled[id] == nil {
                        diagnostics.append(
                            .init(
                                severity: .error,
                                message:
                                    "Add-on \"\(id)\" is not enabled. Add it under `addons:` in project.yml.",
                                file: fileName, field: field, code: .addonNotEnabled, endpointID: endpoint.id,
                                variantName: variant.name))
                    }
                    for problem in addonType.validateMatch(spec) {
                        diagnostics.append(
                            .init(
                                severity: .error, message: problem.message, file: fileName,
                                field: problem.field.map { "\(field).\($0)" } ?? field, code: .invalidAddonMatch,
                                endpointID: endpoint.id, variantName: variant.name))
                    }
                }
            }
        }
        return diagnostics
    }

    private var knownAddons: String {
        addonCatalog.ids.isEmpty ? "none" : addonCatalog.ids.joined(separator: ", ")
    }

    // MARK: - Auth Validation

    private func validateAuth(
        _ auth: ProjectAuthConfig, file: String, field: String, endpointID: String? = nil
    ) -> [ValidationDiagnostic] {
        var diagnostics: [ValidationDiagnostic] = []

        // Rule 11: header_name required for api-key and header types
        switch auth.type {
        case .apiKey, .header:
            if auth.headerName == nil || auth.headerName?.isEmpty == true {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "header_name is required when auth type is \"\(auth.type.rawValue)\".",
                        file: file,
                        field: "\(field).header_name",
                        code: .missingHeaderName,
                        endpointID: endpointID
                    ))
            }
        case .none, .bearer, .basic:
            break
        }

        return diagnostics
    }

    private func validateNetwork(
        _ network: NetworkBehavior?, file: String, field: String, endpointID: String? = nil
    ) -> [ValidationDiagnostic] {
        guard let network else { return [] }
        var diagnostics: [ValidationDiagnostic] = []

        if let latencyMs = network.latencyMs, latencyMs < 0 {
            diagnostics.append(
                .init(
                    severity: .error,
                    message: "latency_ms must be non-negative.",
                    file: file,
                    field: "\(field).latency_ms",
                    code: .invalidLatency,
                    endpointID: endpointID
                ))
        }
        if let jitterMs = network.jitterMs, jitterMs < 0 {
            diagnostics.append(
                .init(
                    severity: .error,
                    message: "jitter_ms must be non-negative.",
                    file: file,
                    field: "\(field).jitter_ms",
                    code: .invalidJitter,
                    endpointID: endpointID
                ))
        }
        if let packetLossPercent = network.packetLossPercent,
            !packetLossPercent.isFinite || !(0...100).contains(packetLossPercent)
        {
            diagnostics.append(
                .init(
                    severity: .error,
                    message: "packet_loss_percent must be finite and between 0 and 100.",
                    file: file,
                    field: "\(field).packet_loss_percent",
                    code: .invalidPacketLoss,
                    endpointID: endpointID
                ))
        }

        return diagnostics
    }

    private func normalizePath(_ path: String) -> String {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        return components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }

    private func routeTemplateKey(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true)
            .map { segment in
                segment.hasPrefix("{") && segment.hasSuffix("}") ? "{}" : String(segment)
            }
            .joined(separator: "/")
    }

    // MARK: - GraphQL Validation

    private func validateGraphQL(_ endpoint: EndpointDocument, fileName: String) -> [ValidationDiagnostic] {
        var diagnostics: [ValidationDiagnostic] = []

        // Rule 13: GraphQL endpoints must have path /graphql and operation.type
        if endpoint.path == "/graphql" && endpoint.operation == nil {
            diagnostics.append(
                .init(
                    severity: .error,
                    message: "GraphQL endpoints (path=/graphql) must define an operation.",
                    file: fileName,
                    field: "operation",
                    code: .graphQLMissingOperation,
                    endpointID: endpoint.id
                ))
        }

        if let operation = endpoint.operation {
            if endpoint.path != "/graphql" {
                diagnostics.append(
                    .init(
                        severity: .warning,
                        message: "Endpoint has an operation but path is not /graphql.",
                        file: fileName,
                        field: "path",
                        code: .operationWithoutGraphQLPath,
                        endpointID: endpoint.id
                    ))
            }

            // Rule 14: At least one of name or document
            if operation.name == nil && operation.document == nil {
                diagnostics.append(
                    .init(
                        severity: .error,
                        message: "GraphQL operation must define at least one of \"name\" or \"document\".",
                        file: fileName,
                        field: "operation",
                        code: .graphQLOperationMissingNameOrDocument,
                        endpointID: endpoint.id
                    ))
            }

            // Rule 15: document must be non-empty after normalization
            if let document = operation.document {
                let trimmed = document.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    diagnostics.append(
                        .init(
                            severity: .error,
                            message: "GraphQL operation document must be non-empty after normalization.",
                            file: fileName,
                            field: "operation.document",
                            code: .graphQLEmptyDocument,
                            endpointID: endpoint.id
                        ))
                }
            }
        }

        return diagnostics
    }
}
