package com.moqserver.testsupport

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * One condition on a request header, evaluated by the server (`POST /_admin/requests/query`).
 * Header predicates need the server to run with `--capture-request-headers`.
 */
public sealed interface MoqHeaderExpectation {
    public val name: String

    /** The header was sent. */
    public data class Present(override val name: String) : MoqHeaderExpectation

    /** The header was not sent. */
    public data class Absent(override val name: String) : MoqHeaderExpectation

    /** The header was sent with this auth scheme (case-insensitive), e.g. `Scheme("Authorization", "Bearer")`. */
    public data class Scheme(override val name: String, val scheme: String) : MoqHeaderExpectation

    /**
     * The header carried this credential (the token alone, without `Bearer `). The server compares
     * fingerprints; the value is never stored.
     */
    public data class Fingerprint(override val name: String, val credential: String) : MoqHeaderExpectation

    /** The header had exactly this value. Refused for credential headers, which store no value. */
    public data class Equals(override val name: String, val value: String) : MoqHeaderExpectation
}

/**
 * One condition on a query parameter, evaluated by the server (`POST /_admin/requests/query`).
 * Query expectations need the server to run with `--capture-request-query`. Names are
 * case-sensitive; values are compared after percent-decoding.
 */
public sealed interface MoqQueryExpectation {
    public val name: String

    /** The parameter was sent. */
    public data class Present(override val name: String) : MoqQueryExpectation

    /** The parameter was not sent. */
    public data class Absent(override val name: String) : MoqQueryExpectation

    /**
     * The parameter was sent with exactly this value, e.g. `Equals("status", "done")`. Refused for
     * credential parameters (`api_key`, `access_token`, a bundle's `redact:` names, ...), which store no value.
     */
    public data class Equals(override val name: String, val value: String) : MoqQueryExpectation

    /** A credential parameter carried this value. The server compares fingerprints. */
    public data class Fingerprint(override val name: String, val credential: String) : MoqQueryExpectation
}

/**
 * A question about request history, answered by the server. Every field is optional; see
 * `docs/ADMIN_API.md` ("Request queries") for the exact semantics.
 */
public data class MoqRequestQuery(
    /** A matched endpoint key, e.g. `GET /v1/users/{id}`. */
    val endpoint: String? = null,
    val method: String? = null,
    /** A concrete request path, e.g. `/v1/users/42`. */
    val path: String? = null,
    /** Unix seconds from [MoqClient.mark]; only rows at or after it. */
    val since: Double? = null,
    val rejected: Boolean? = null,
    /** `true` keeps only requests to paths no endpoint serves (see [MoqRequestRecord.isUnmatched]). */
    val unmatched: Boolean? = null,
    val headers: List<MoqHeaderExpectation> = emptyList(),
    val claims: Map<String, String> = emptyMap(),
    /** Exact match count expected; `null` means at least one. */
    val times: Int? = null,
    val scope: Scope? = null,
    val includeUnattributed: Boolean? = null,
    val query: List<MoqQueryExpectation> = emptyList(),
    /** Conditions on the JSON request body; see [MoqBodyExpectation]. */
    val body: List<MoqBodyExpectation> = emptyList(),
    /** Keys on which the matched requests must all differ; see [MoqRequestKey]. */
    val distinct: List<MoqRequestKey> = emptyList(),
    /** Keys whose value must increase from each matched request to the next. */
    val increasing: List<MoqRequestKey> = emptyList(),
) {
    /** The server capabilities this query relies on beyond `request-query`. */
    internal val requiredCapabilities: List<String>
        get() = buildList {
            if (body.isNotEmpty()) add("request-body-predicates")
            if (distinct.isNotEmpty()) add("request-query-distinct")
            if (increasing.isNotEmpty()) add("request-query-increasing")
        }

    public enum class Scope {
        /** This client's history: its session's, or the global one without a session. */
        @SerialName("session")
        SESSION,

        /**
         * Global rows recorded since this client's session was created: requests that reached the
         * server without a valid `X-Mock-Session` while the test ran.
         */
        @SerialName("sessionless")
        SESSIONLESS,
    }

    internal fun wire(): RequestQueryWire =
        RequestQueryWire(
            endpoint = endpoint, method = method, path = path, since = since, rejected = rejected,
            unmatched = unmatched, headers = headers.takeIf { it.isNotEmpty() }?.map(::wire),
            claims = claims.takeIf { it.isNotEmpty() }, times = times, scope = scope,
            includeUnattributed = includeUnattributed, query = query.takeIf { it.isNotEmpty() }?.map(::wire),
            body = body.takeIf { it.isNotEmpty() }?.map { it.wire() },
            distinct = distinct.takeIf { it.isNotEmpty() }?.map { it.wire },
            increasing = increasing.takeIf { it.isNotEmpty() }?.map { it.wire },
        )

    private fun wire(expectation: MoqHeaderExpectation): HeaderPredicateWire =
        when (expectation) {
            is MoqHeaderExpectation.Present -> HeaderPredicateWire(expectation.name, present = true)
            is MoqHeaderExpectation.Absent -> HeaderPredicateWire(expectation.name, present = false)
            is MoqHeaderExpectation.Scheme -> HeaderPredicateWire(expectation.name, scheme = expectation.scheme)
            is MoqHeaderExpectation.Fingerprint ->
                HeaderPredicateWire(expectation.name, fingerprintOf = expectation.credential)
            is MoqHeaderExpectation.Equals -> HeaderPredicateWire(expectation.name, equals = expectation.value)
        }

    private fun wire(expectation: MoqQueryExpectation): QueryPredicateWire =
        when (expectation) {
            is MoqQueryExpectation.Present -> QueryPredicateWire(expectation.name, present = true)
            is MoqQueryExpectation.Absent -> QueryPredicateWire(expectation.name, present = false)
            is MoqQueryExpectation.Equals -> QueryPredicateWire(expectation.name, equals = expectation.value)
            is MoqQueryExpectation.Fingerprint ->
                QueryPredicateWire(expectation.name, fingerprintOf = expectation.credential)
        }
}

@Serializable
internal data class RequestQueryWire(
    val endpoint: String? = null,
    val method: String? = null,
    val path: String? = null,
    val since: Double? = null,
    val rejected: Boolean? = null,
    val unmatched: Boolean? = null,
    val headers: List<HeaderPredicateWire>? = null,
    val claims: Map<String, String>? = null,
    val times: Int? = null,
    val scope: MoqRequestQuery.Scope? = null,
    val includeUnattributed: Boolean? = null,
    val query: List<QueryPredicateWire>? = null,
    val body: List<BodyPredicateWire>? = null,
    val distinct: List<String>? = null,
    val increasing: List<String>? = null,
)

@Serializable
internal data class QueryPredicateWire(
    val name: String,
    val present: Boolean? = null,
    val equals: String? = null,
    val fingerprintOf: String? = null,
)

@Serializable
internal data class HeaderPredicateWire(
    val name: String,
    val present: Boolean? = null,
    val scheme: String? = null,
    val fingerprintOf: String? = null,
    val equals: String? = null,
)

@Serializable
internal data class VariantSelectionWire(val variant: String, val times: Int? = null)

@Serializable
public data class MoqRequestNearMiss(
    val request: MoqRequestRecord,
    /** The predicates this request failed, e.g. `authorization scheme Bearer`. */
    val failed: List<String>,
)

/**
 * A request whose body expectations the server could not check: its body was truncated, withheld, or is
 * JSON beyond the server's limits.
 */
@Serializable
public data class MoqRequestUndecided(
    val request: MoqRequestRecord,
    /** Why, e.g. `body truncated: 4096 of 18234 bytes captured`. */
    val reason: String,
)

/** The server's verdict on a [MoqRequestQuery]. */
@Serializable
public data class MoqRequestQueryResult(
    val ok: Boolean,
    val count: Int,
    val expected: Int? = null,
    /** Matching requests, oldest first, so a test can compare a retry with the first call. */
    val matched: List<MoqRequestRecord> = emptyList(),
    val nearMisses: List<MoqRequestNearMiss> = emptyList(),
    /** Session-less requests with no token claims, when a session check filtered by claims. */
    val unattributed: List<MoqRequestRecord> = emptyList(),
    /** A readable verdict, used as the assertion failure message. */
    val message: String,
    /**
     * Requests whose body expectations could not be checked (a truncated or withheld body, or JSON beyond
     * the server's limits). While any exist, a check with `times` fails; for truncated bodies, raise
     * `serve --capture-request-bodies`. Empty from an older server.
     */
    val undecided: List<MoqRequestUndecided> = emptyList(),
    /** The `distinct` and `increasing` keys that did not hold. Empty from an older server. */
    val failedComparisons: List<MoqFailedComparison> = emptyList(),
)

/** Thrown by the `assert…` request checks; the message is the server's verdict. */
public class MoqRequestAssertionException(public val result: MoqRequestQueryResult) : AssertionError(result.message)
