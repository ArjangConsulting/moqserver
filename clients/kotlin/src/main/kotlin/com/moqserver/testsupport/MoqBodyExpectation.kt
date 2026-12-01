package com.moqserver.testsupport

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive

/**
 * One condition on the JSON request body, evaluated by the server (`POST /_admin/requests/query`).
 * Body expectations need the server to run with `--capture-request-bodies <bytes>`; the client checks
 * once that the server supports them.
 *
 * [path] is RFC 9535 JSONPath: `$.type`, `$.items[*].qty`, `$..id`, `$.items[?@.sku == 'A1'].qty`. The
 * condition holds when at least one selected node satisfies every operator that is set; [all] and
 * [none] change that. Comparisons never convert between types, so `"5"` is not `5`.
 *
 * ```kotlin
 * client.assertRequest("POST /v1/events", times = 1, body = listOf(MoqBodyExpectation.equalTo("$.type", "purchase")))
 * client.assertRequest(
 *     "POST /v1/orders",
 *     body = listOf(MoqBodyExpectation.greaterThan("$.items[*].qty", 0).all(), MoqBodyExpectation.absent("$.coupon")),
 * )
 * ```
 *
 * Credential members (`password`, `refresh_token`, ...) are redacted by the server; compare them with
 * [fingerprint].
 */
public data class MoqBodyExpectation(
    val path: String,
    val quantifier: Quantifier? = null,
    /** `true`: the path selects something. `false`: it selects nothing. */
    val present: Boolean? = null,
    /** Deep equality; `1` equals `1.0`, object member order does not matter. Sent as `equals`. */
    val equalTo: JsonElement? = null,
    /** The node equals one of these. Sent as `in`. */
    val oneOf: List<JsonElement>? = null,
    val contains: String? = null,
    val startsWith: String? = null,
    val endsWith: String? = null,
    /** Found anywhere in the string; use `^...$` for a whole-string match. */
    val matchesRegex: String? = null,
    val greaterThan: JsonElement? = null,
    val atLeast: JsonElement? = null,
    val lessThan: JsonElement? = null,
    val atMost: JsonElement? = null,
    val type: JsonType? = null,
    /** Unicode scalars of a string, elements of an array, or members of an object. */
    val length: Int? = null,
    /** A credential the server fingerprints and compares; the value is never stored. */
    val fingerprintOf: String? = null,
    /** Ignore case in [equalTo], [oneOf], [contains], [startsWith], [endsWith] and [matchesRegex]. */
    val ignoreCase: Boolean? = null,
) {
    @Serializable
    public enum class Quantifier {
        @SerialName("any")
        ANY,

        @SerialName("all")
        ALL,

        @SerialName("none")
        NONE,
    }

    @Serializable
    public enum class JsonType {
        @SerialName("string")
        STRING,

        @SerialName("number")
        NUMBER,

        /** A number with no fractional part, such as `3` or `1.0`. */
        @SerialName("integer")
        INTEGER,

        @SerialName("boolean")
        BOOLEAN,

        @SerialName("null")
        NULL,

        @SerialName("object")
        OBJECT,

        @SerialName("array")
        ARRAY,
    }

    /** Every selected node must satisfy the condition, and at least one must be selected. */
    public fun all(): MoqBodyExpectation = copy(quantifier = Quantifier.ALL)

    /** No selected node may satisfy the condition; holds when nothing is selected. */
    public fun none(): MoqBodyExpectation = copy(quantifier = Quantifier.NONE)

    public fun ignoringCase(): MoqBodyExpectation = copy(ignoreCase = true)

    /**
     * Adds [other]'s operators to this condition, for checks on one node such as "greater than 0 and
     * less than 10". Both must have the same path, and [other] no quantifier of its own.
     */
    public fun and(other: MoqBodyExpectation): MoqBodyExpectation {
        require(other.path == path) { "and() combines conditions on one path: $path and ${other.path}" }
        require(other.quantifier == null) { "Set all() or none() on the combined condition, not on its parts" }
        return copy(
            present = other.present ?: present,
            equalTo = other.equalTo ?: equalTo,
            oneOf = other.oneOf ?: oneOf,
            contains = other.contains ?: contains,
            startsWith = other.startsWith ?: startsWith,
            endsWith = other.endsWith ?: endsWith,
            matchesRegex = other.matchesRegex ?: matchesRegex,
            greaterThan = other.greaterThan ?: greaterThan,
            atLeast = other.atLeast ?: atLeast,
            lessThan = other.lessThan ?: lessThan,
            atMost = other.atMost ?: atMost,
            type = other.type ?: type,
            length = other.length ?: length,
            fingerprintOf = other.fingerprintOf ?: fingerprintOf,
            ignoreCase = other.ignoreCase ?: ignoreCase,
        )
    }

    internal fun wire(): BodyPredicateWire =
        BodyPredicateWire(
            path = path, quantifier = quantifier, present = present, equalTo = equalTo, oneOf = oneOf,
            contains = contains, startsWith = startsWith, endsWith = endsWith, matchesRegex = matchesRegex,
            greaterThan = greaterThan, atLeast = atLeast, lessThan = lessThan, atMost = atMost, type = type,
            length = length, fingerprintOf = fingerprintOf, ignoreCase = ignoreCase,
        )

    public companion object {
        /** The path selects something; a `null` member counts. */
        @JvmStatic public fun present(path: String): MoqBodyExpectation = MoqBodyExpectation(path, present = true)

        /** The path selects nothing. */
        @JvmStatic public fun absent(path: String): MoqBodyExpectation = MoqBodyExpectation(path, present = false)

        @JvmStatic
        public fun equalTo(path: String, value: String): MoqBodyExpectation = equalTo(path, JsonPrimitive(value))

        @JvmStatic
        public fun equalTo(path: String, value: Number): MoqBodyExpectation = equalTo(path, JsonPrimitive(value))

        @JvmStatic
        public fun equalTo(path: String, value: Boolean): MoqBodyExpectation = equalTo(path, JsonPrimitive(value))

        /** Pass `JsonNull` for "the member is null". */
        @JvmStatic
        public fun equalTo(path: String, value: JsonElement): MoqBodyExpectation =
            MoqBodyExpectation(path, equalTo = value)

        @JvmStatic
        public fun oneOf(path: String, values: List<JsonElement>): MoqBodyExpectation =
            MoqBodyExpectation(path, oneOf = values)

        @JvmStatic
        public fun oneOf(path: String, vararg values: String): MoqBodyExpectation =
            oneOf(path, values.map(::JsonPrimitive))

        @JvmStatic
        public fun contains(path: String, text: String): MoqBodyExpectation = MoqBodyExpectation(path, contains = text)

        @JvmStatic
        public fun startsWith(path: String, text: String): MoqBodyExpectation =
            MoqBodyExpectation(path, startsWith = text)

        @JvmStatic
        public fun endsWith(path: String, text: String): MoqBodyExpectation = MoqBodyExpectation(path, endsWith = text)

        @JvmStatic
        public fun matchesRegex(path: String, pattern: String): MoqBodyExpectation =
            MoqBodyExpectation(path, matchesRegex = pattern)

        /** A number greater than [value], or, for a string, after it by Unicode scalar (ISO 8601 dates sort). */
        @JvmStatic
        public fun greaterThan(path: String, value: Number): MoqBodyExpectation =
            MoqBodyExpectation(path, greaterThan = JsonPrimitive(value))

        @JvmStatic
        public fun greaterThan(path: String, value: String): MoqBodyExpectation =
            MoqBodyExpectation(path, greaterThan = JsonPrimitive(value))

        @JvmStatic
        public fun atLeast(path: String, value: Number): MoqBodyExpectation =
            MoqBodyExpectation(path, atLeast = JsonPrimitive(value))

        @JvmStatic
        public fun atLeast(path: String, value: String): MoqBodyExpectation =
            MoqBodyExpectation(path, atLeast = JsonPrimitive(value))

        @JvmStatic
        public fun lessThan(path: String, value: Number): MoqBodyExpectation =
            MoqBodyExpectation(path, lessThan = JsonPrimitive(value))

        @JvmStatic
        public fun lessThan(path: String, value: String): MoqBodyExpectation =
            MoqBodyExpectation(path, lessThan = JsonPrimitive(value))

        @JvmStatic
        public fun atMost(path: String, value: Number): MoqBodyExpectation =
            MoqBodyExpectation(path, atMost = JsonPrimitive(value))

        @JvmStatic
        public fun atMost(path: String, value: String): MoqBodyExpectation =
            MoqBodyExpectation(path, atMost = JsonPrimitive(value))

        @JvmStatic
        public fun type(path: String, type: JsonType): MoqBodyExpectation = MoqBodyExpectation(path, type = type)

        @JvmStatic
        public fun length(path: String, length: Int): MoqBodyExpectation = MoqBodyExpectation(path, length = length)

        /** A selected credential carried [credential]; the server compares fingerprints. */
        @JvmStatic
        public fun fingerprint(path: String, credential: String): MoqBodyExpectation =
            MoqBodyExpectation(path, fingerprintOf = credential)
    }
}

@Serializable
internal data class BodyPredicateWire(
    val path: String,
    val quantifier: MoqBodyExpectation.Quantifier? = null,
    val present: Boolean? = null,
    @SerialName("equals") val equalTo: JsonElement? = null,
    @SerialName("in") val oneOf: List<JsonElement>? = null,
    val contains: String? = null,
    val startsWith: String? = null,
    val endsWith: String? = null,
    val matchesRegex: String? = null,
    @SerialName("gt") val greaterThan: JsonElement? = null,
    @SerialName("gte") val atLeast: JsonElement? = null,
    @SerialName("lt") val lessThan: JsonElement? = null,
    @SerialName("lte") val atMost: JsonElement? = null,
    val type: MoqBodyExpectation.JsonType? = null,
    val length: Int? = null,
    val fingerprintOf: String? = null,
    val ignoreCase: Boolean? = null,
)
