import XCTest
@testable import ProjectJadeShared

/// Per-message Gmail fetches: retry transient failures, skip what still fails, never swallow auth errors.
final class GmailRetryPolicyTests: XCTestCase {
    private actor Attempts {
        var counts: [String: Int] = [:]
        var sleeps: [TimeInterval] = []
        func next(_ id: String) -> Int {
            counts[id, default: 0] += 1
            return counts[id]!
        }
        func slept(_ seconds: TimeInterval) { sleeps.append(seconds) }
        func count(_ id: String) -> Int { counts[id] ?? 0 }
    }

    private func http(_ status: Int, retryAfter: TimeInterval? = nil) -> GmailHTTPError {
        GmailHTTPError(statusCode: status, retryAfter: retryAfter, context: "test")
    }

    // MARK: Classification

    func testClassification() {
        for status in [429, 500, 502, 503, 504] {
            XCTAssertEqual(GmailRetryPolicy.classify(http(status)), .transient(retryAfter: nil), "HTTP \(status)")
        }
        XCTAssertEqual(GmailRetryPolicy.classify(http(429, retryAfter: 3)), .transient(retryAfter: 3))
        XCTAssertEqual(GmailRetryPolicy.classify(http(401)), .fatal)
        XCTAssertEqual(GmailRetryPolicy.classify(http(403)), .fatal)
        XCTAssertEqual(GmailRetryPolicy.classify(http(404)), .skippable)
        XCTAssertEqual(GmailRetryPolicy.classify(GmailAPIError.tokenExpired), .fatal)
        XCTAssertEqual(GmailRetryPolicy.classify(URLError(.timedOut)), .transient(retryAfter: nil))
        XCTAssertEqual(GmailRetryPolicy.classify(URLError(.networkConnectionLost)), .transient(retryAfter: nil))
        XCTAssertEqual(GmailRetryPolicy.classify(URLError(.cancelled)), .fatal)
        XCTAssertEqual(GmailRetryPolicy.classify(CancellationError()), .fatal)
    }

    func testBackoffGrowsHonoursRetryAfterAndIsCapped() {
        let policy = GmailRetryPolicy.standard
        XCTAssertEqual(policy.delay(beforeRetry: 1, retryAfter: nil, jitter: 1), 0.5, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(beforeRetry: 2, retryAfter: nil, jitter: 1), 1.0, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(beforeRetry: 2, retryAfter: nil, jitter: 0), 0.5, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(beforeRetry: 10, retryAfter: nil, jitter: 1), policy.maxDelay, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(beforeRetry: 1, retryAfter: 3, jitter: 1), 3, accuracy: 0.0001)
        XCTAssertEqual(policy.delay(beforeRetry: 1, retryAfter: 600, jitter: 1), policy.maxRetryAfter, accuracy: 0.0001)
    }

    func testRetryAfterHeaderParsing() {
        XCTAssertEqual(GmailHTTPError.parseRetryAfter("7"), 7)
        XCTAssertNil(GmailHTTPError.parseRetryAfter(nil))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let later = "Fri, 15 Jan 2027 08:00:05 GMT"
        let parsed = GmailHTTPError.parseRetryAfter(later, now: now)
        XCTAssertNotNil(parsed)
    }

    // MARK: Batch fetch

    func testTransient500ThenSuccessIsRetried() async throws {
        let attempts = Attempts()
        let result = try await GmailBatchFetch.fetch(
            ids: ["a", "b"],
            sleep: { await attempts.slept($0) }
        ) { id -> String in
            let n = await attempts.next(id)
            if id == "a", n == 1 { throw GmailHTTPError(statusCode: 500, context: "test") }
            return id
        }
        XCTAssertEqual(Set(result.items), ["a", "b"])
        XCTAssertTrue(result.skippedIds.isEmpty)
        let aAttempts = await attempts.count("a")
        XCTAssertEqual(aAttempts, 2)
    }

    func testRateLimitWaitsForRetryAfter() async throws {
        let attempts = Attempts()
        _ = try await GmailBatchFetch.fetch(
            ids: ["a"],
            sleep: { await attempts.slept($0) }
        ) { id -> String in
            if await attempts.next(id) == 1 { throw GmailHTTPError(statusCode: 429, retryAfter: 2, context: "test") }
            return id
        }
        let sleeps = await attempts.sleeps
        XCTAssertEqual(sleeps, [2])
    }

    func testPersistent500IsSkippedAndTheRestComplete() async throws {
        let attempts = Attempts()
        let result = try await GmailBatchFetch.fetch(
            ids: ["a", "b", "c", "d", "e", "f", "g"],
            sleep: { await attempts.slept($0) }
        ) { id -> String in
            _ = await attempts.next(id)
            if id == "c" { throw GmailHTTPError(statusCode: 500, context: "test") }
            return id
        }
        XCTAssertEqual(Set(result.items), ["a", "b", "d", "e", "f", "g"])
        XCTAssertEqual(result.skippedIds, ["c"])
        let cAttempts = await attempts.count("c")
        XCTAssertEqual(cAttempts, GmailRetryPolicy.standard.maxAttempts, "retried up to the limit, no more")
    }

    func testNotFoundIsSkippedWithoutRetrying() async throws {
        let attempts = Attempts()
        let result = try await GmailBatchFetch.fetch(ids: ["gone"], sleep: { _ in }) { id -> String in
            _ = await attempts.next(id)
            throw GmailHTTPError(statusCode: 404, context: "test")
        }
        XCTAssertEqual(result.skippedIds, ["gone"])
        let count = await attempts.count("gone")
        XCTAssertEqual(count, 1)
    }

    func testUnauthorizedIsNotSwallowed() async {
        let attempts = Attempts()
        do {
            _ = try await GmailBatchFetch.fetch(ids: ["a", "b"], sleep: { _ in }) { id -> String in
                _ = await attempts.next(id)
                if id == "b" { throw GmailHTTPError(statusCode: 401, context: "test") }
                return id
            }
            XCTFail("A 401 must end the fetch so the account's auth handling runs")
        } catch let error as GmailHTTPError {
            XCTAssertEqual(error.statusCode, 401)
            let count = await attempts.count("b")
            XCTAssertEqual(count, 1, "auth errors aren't retried")
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    // MARK: Daily trigger

    func testDailyRunNeedsAtLeastOneAccountSyncedThisRefresh() {
        let start = Date(timeIntervalSince1970: 1_000)
        var synced = AccountHealth(email: "a@example.com", status: .healthy, lastSuccessfulSync: start.addingTimeInterval(5))
        let failed = AccountHealth(email: "b@example.com", status: .error("offline"), lastSuccessfulSync: start.addingTimeInterval(-86_400))
        XCTAssertTrue(DashboardDataManager.anyAccountSynced([synced, failed], since: start), "one account is enough")
        XCTAssertFalse(DashboardDataManager.anyAccountSynced([failed], since: start), "an offline refresh doesn't count")
        synced.lastSuccessfulSync = nil
        XCTAssertFalse(DashboardDataManager.anyAccountSynced([synced], since: start))
    }
}
