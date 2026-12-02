package com.moqserver.testsupport

import kotlinx.serialization.Serializable

/**
 * A value every matched request carries, compared across the requests by the `distinct` and
 * `increasing` arguments of `assertRequest`. A credential header or parameter compares by the
 * fingerprint the server recorded, so no raw token is needed: `Header("Authorization")` proves a
 * retry sent a different token.
 */
public sealed interface MoqRequestKey {
    /** The key as the server reads it, e.g. `header:Authorization`. */
    public val wire: String

    /** A request header (case-insensitive name). Needs `serve --capture-request-headers`. */
    public data class Header(val name: String) : MoqRequestKey {
        override val wire: String get() = "header:$name"
    }

    /** A query parameter (case-sensitive name). Needs `serve --capture-request-query`. */
    public data class Query(val name: String) : MoqRequestKey {
        override val wire: String get() = "query:$name"
    }

    /** A token claim the `jwt-claims` add-on records; list it under `trace_claims`. */
    public data class Claim(val name: String) : MoqRequestKey {
        override val wire: String get() = "claim:$name"
    }

    /**
     * A single value in the JSON body, by a path of names and indexes such as `$.user.id`. Needs
     * `serve --capture-request-bodies <bytes>`.
     */
    public data class Body(val path: String) : MoqRequestKey {
        override val wire: String get() = "body:$path"
    }
}

/** A `distinct` or `increasing` key that did not hold over the matched requests. */
@Serializable
public data class MoqFailedComparison(
    /** `distinct` or `increasing`. */
    val check: String,
    /** The key as the server normalized it, e.g. `header:authorization`. */
    val key: String,
    /** Why, naming requests by their position in `matched`. */
    val reason: String,
    /** Ids of the requests concerned. */
    val requests: List<String> = emptyList(),
)
