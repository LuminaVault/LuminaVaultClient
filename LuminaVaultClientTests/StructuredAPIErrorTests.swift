// LuminaVaultClient/LuminaVaultClientTests/StructuredAPIErrorTests.swift
//
// `parse` used to require both `code` and `message`. Hummingbird's plain
// `HTTPError` emits only `message`, so every such failure — an unreachable
// Hermes, a rejected vault, a bad request — was flattened into the useless
// "Server error (N)." These pin the message through.

@testable import LuminaVaultClient
import XCTest

final class StructuredAPIErrorTests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    func testRateLimitNamesTheRealWait() {
        let cases: [(TimeInterval?, String)] = [
            (nil, "Too many requests. Try again in a minute."),
            (0, "Too many requests. Try again in a minute."),
            (1, "Too many requests. Try again in 1 second."),
            (42, "Too many requests. Try again in 42 seconds."),
            (60, "Too many requests. Try again in a minute."),
            (600, "Too many requests. Try again in 10 minutes."),
            (7200, "You've hit today's limit. Try again later."),
        ]
        for (wait, text) in cases {
            XCTAssertEqual(APIError.rateLimited(retryAfter: wait).userFacingMessage, text)
        }
    }

    /// The body the server's limiter sends. Its message is not for people.
    func testThePlainLimitBecomesAWait() {
        let error = APIError.tooManyRequests(
            data: data(#"{"error":{"message":"rate limit exceeded"}}"#), retryAfterHeader: "42"
        )
        XCTAssertEqual(error.userFacingMessage, "Too many requests. Try again in 42 seconds.")
    }

    func testA429WithItsOwnMeaningKeepsItsBody() {
        let cap = #"{"error":{"code":"usage_cap_exceeded","message":"Today's limit is used up.","cta":["add_key"]}}"#
        let capped = APIError.tooManyRequests(data: data(cap), retryAfterHeader: "9000")
        XCTAssertEqual(capped.userFacingMessage, "Today's limit is used up.")
        XCTAssertEqual(capped.chatRecoveryActions, [.addKey])
        XCTAssertEqual(BrainLoadErrors.friendly(capped), "Today's limit is used up.")

        let daily = data(#"{"error":{"message":"daily_limit_reached"}}"#)
        XCTAssertEqual(
            APIError.tooManyRequests(data: daily, retryAfterHeader: nil).structuredError?.message, "daily_limit_reached"
        )
    }

    func testParsesFullEnvelope() {
        let parsed = StructuredAPIError.parse(
            from: data(#"{"error":{"code":"byok_keys_required","message":"Add an LLM API key.","cta":["add_key"]}}"#)
        )
        XCTAssertEqual(parsed?.code, "byok_keys_required")
        XCTAssertEqual(parsed?.message, "Add an LLM API key.")
        XCTAssertEqual(parsed?.cta, ["add_key"])
    }

    /// The regression this file exists for: Hummingbird's `HTTPError`.
    func testParsesMessageWithoutCode() {
        let parsed = StructuredAPIError.parse(from: data(#"{"error":{"message":"hermes_unreachable"}}"#))
        XCTAssertEqual(parsed?.message, "hermes_unreachable")
        XCTAssertEqual(parsed?.code, "", "absent code should be empty, not a parse failure")
        XCTAssertEqual(parsed?.cta, [])
    }

    func testMessageOnlyEnvelopeReachesTheUser() {
        let error = APIError.httpError(statusCode: 502, data: data(#"{"error":{"message":"hermes_unreachable"}}"#))
        XCTAssertEqual(error.userFacingMessage, "hermes_unreachable")
        XCTAssertNotEqual(error.userFacingMessage, "Server error (502).")
    }

    func testCodeWithoutMessageIsNotUsable() {
        XCTAssertNil(StructuredAPIError.parse(from: data(#"{"error":{"code":"nope"}}"#)))
    }

    func testEmptyMessageIsRejectedSoTheStatusFallbackWins() {
        let parsed = StructuredAPIError.parse(from: data(#"{"error":{"message":""}}"#))
        XCTAssertNil(parsed, "an empty message is worse than the status line")
        let error = APIError.httpError(statusCode: 500, data: data(#"{"error":{"message":""}}"#))
        XCTAssertEqual(error.userFacingMessage, "Server error (500).")
    }

    func testNonEnvelopeBodiesStillFallBack() {
        XCTAssertNil(StructuredAPIError.parse(from: data("not json")))
        XCTAssertNil(StructuredAPIError.parse(from: data(#"{"paywall":true,"paywallId":"default"}"#)))
    }

    /// A code-less envelope must not accidentally match a recovery action.
    func testRecoveryActionsAreEmptyWithoutCode() {
        let error = APIError.httpError(statusCode: 403, data: data(#"{"error":{"message":"nope"}}"#))
        XCTAssertTrue(error.chatRecoveryActions.isEmpty)
    }

    func testLegacyByokCodeStillYieldsRecoveryActions() {
        let error = APIError.httpError(
            statusCode: 403,
            data: data(#"{"error":{"code":"byok_keys_required","message":"Add a key."}}"#)
        )
        XCTAssertEqual(error.chatRecoveryActions, [.addKey, .switchToManaged])
    }
}
