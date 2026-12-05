package com.moqserver.testsupport

import java.util.concurrent.atomic.AtomicBoolean

/**
 * One moqserver session for one test, with the closing checks a test runs before releasing it.
 * Mirrors the Swift `MoqTestSession`.
 *
 * Constructing it opens a session on the server [admin][MoqClient] points at; hand [id] to the app
 * the way the app reads it. In teardown, [finish] stops the app (the hook you pass), runs the
 * enabled [checks], and then always closes the session. It throws one [MoqTestSessionException]
 * that lists every failure, so a failed check never leaves the session open and never hides the
 * checks after it.
 *
 * Stopping the app before the checks keeps its lifetime inside the session, so a late request can't
 * reach the server with a released session ID (see `docs/NON_GOALS.md`). A session that is never
 * finished stays open until the server's idle timeout. Calls block, like [MoqClient]'s.
 */
public class MoqTestSession @JvmOverloads constructor(admin: MoqClient, checks: Checks = Checks()) {
    /** The closing checks [finish] runs, in this order. All are on by default. */
    public data class Checks(
        /** No request that carried this session went to a path the bundle doesn't mock. */
        val unmatchedRequests: Boolean = true,
        /** The server refused no request that carried this session. */
        val rejectedRequests: Boolean = true,
        /**
         * No request reached the server without a valid session since this one opened. Without
         * [claims], another worker's session-less traffic on a shared server counts too.
         */
        val requestsCarrySession: Boolean = true,
        /** Counts only session-less requests whose token carries these claims (e.g. `sub`). */
        val claims: Map<String, String> = emptyMap(),
        /** With [claims], also counts session-less requests that carry no token. */
        val includeUnattributed: Boolean = false,
    )

    /** The client scoped to this session, for the test's own requests and assertions. */
    public val client: MoqClient = admin.createSession()

    /** The session ID the app must send as `X-Mock-Session`. */
    public val id: String = client.sessionId ?: throw MoqControlException.Transport("Missing session ID")

    /**
     * The checks to run at [finish]. Change them during the test, e.g.
     * `session.checks = session.checks.copy(claims = mapOf("sub" to uid))` once it knows its user.
     */
    @Volatile
    public var checks: Checks = checks

    private val finished = AtomicBoolean(false)

    /**
     * Runs [beforeChecks] (stop the app here), then the enabled checks, then closes the session even
     * when an earlier step failed. Throws [MoqTestSessionException] listing every failure. Only the
     * first call does anything.
     */
    @JvmOverloads
    public fun finish(beforeChecks: () -> Unit = {}) {
        if (!finished.compareAndSet(false, true)) return
        val failures = mutableListOf<MoqTestSessionException.Failure>()
        fun run(step: MoqTestSessionException.Step, action: () -> Unit) {
            try {
                action()
            } catch (error: Throwable) {
                failures += MoqTestSessionException.Failure(step, error)
            }
        }
        run(MoqTestSessionException.Step.BEFORE_CHECKS, beforeChecks)
        val checks = checks
        if (checks.unmatchedRequests) {
            run(MoqTestSessionException.Step.UNMATCHED_REQUESTS) { client.assertNoUnmatchedRequests() }
        }
        if (checks.rejectedRequests) {
            run(MoqTestSessionException.Step.REJECTED_REQUESTS) { client.assertNoRejectedRequests() }
        }
        if (checks.requestsCarrySession) {
            run(MoqTestSessionException.Step.REQUESTS_CARRY_SESSION) {
                client.assertAllRequestsCarrySession(checks.claims, checks.includeUnattributed)
            }
        }
        run(MoqTestSessionException.Step.CLOSE_SESSION) { client.closeSession() }
        if (failures.isNotEmpty()) throw MoqTestSessionException(id, failures)
    }

    /** Finishes after [withTestSession]'s body, attaching closing failures to [bodyFailure] if any. */
    @PublishedApi
    internal fun finishAfterBody(bodyFailure: Throwable?, beforeChecks: () -> Unit) {
        if (bodyFailure == null) return finish(beforeChecks)
        try {
            finish(beforeChecks)
        } catch (closing: MoqTestSessionException) {
            bodyFailure.addSuppressed(closing)
        }
    }
}

/**
 * Opens a [MoqTestSession], runs [body] with it, then finishes it as [MoqTestSession.finish] does.
 * When [body] throws, its exception is rethrown unchanged, with any closing failure attached as a
 * suppressed [MoqTestSessionException]. [body] is inlined, so it may call suspend functions, and a
 * `return` out of it still finishes the session. Opening and finishing block the calling thread.
 */
public inline fun <T> MoqClient.withTestSession(
    checks: MoqTestSession.Checks = MoqTestSession.Checks(),
    noinline beforeChecks: () -> Unit = {},
    body: (MoqTestSession) -> T,
): T {
    val session = MoqTestSession(this, checks)
    var bodyFailure: Throwable? = null
    try {
        return body(session)
    } catch (failure: Throwable) {
        bodyFailure = failure
        throw failure
    } finally {
        session.finishAfterBody(bodyFailure, beforeChecks)
    }
}

/** Every failure from closing a [MoqTestSession], in the order the steps ran. */
public class MoqTestSessionException(public val sessionId: String, public val failures: List<Failure>) :
    AssertionError(describe(sessionId, failures)) {
    public enum class Step(public val label: String) {
        BEFORE_CHECKS("before checks"),
        UNMATCHED_REQUESTS("unmatched requests"),
        REJECTED_REQUESTS("rejected requests"),
        REQUESTS_CARRY_SESSION("requests carry session"),
        CLOSE_SESSION("close session"),
    }

    public class Failure(public val step: Step, public val error: Throwable)

    init {
        failures.forEach { addSuppressed(it.error) }
    }

    private companion object {
        fun describe(sessionId: String, failures: List<Failure>): String =
            (
                listOf("moqserver session $sessionId: ${failures.size} failure(s)") +
                    failures.map { "[${it.step.label}] ${(it.error.message ?: it.error.toString()).replace("\n", "\n  ")}" }
            ).joinToString("\n")
    }
}
