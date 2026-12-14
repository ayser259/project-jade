//
//  GmailRetryPolicy.swift
//  ProjectJadeShared
//
//  Retry and skip rules for per-message Gmail fetches. Gmail sometimes returns a 5xx or 429 for a
//  single message; that message is retried a couple of times with backoff and, if it still fails,
//  skipped so the rest of the sync completes. Auth failures (401/403, expired tokens) are never
//  skipped: they end the account's sync so the existing reconnect handling runs.
//

import Foundation

/// A non-200 response from a Gmail REST call.
public struct GmailHTTPError: LocalizedError, Sendable, Equatable {
    public let statusCode: Int
    /// Seconds from a `Retry-After` header, if Gmail sent one.
    public let retryAfter: TimeInterval?
    public let context: String

    public init(statusCode: Int, retryAfter: TimeInterval? = nil, context: String) {
        self.statusCode = statusCode
        self.retryAfter = retryAfter
        self.context = context
    }

    public init(response: URLResponse?, context: String) {
        let http = response as? HTTPURLResponse
        self.statusCode = http?.statusCode ?? -1
        self.retryAfter = http.flatMap { Self.parseRetryAfter($0.value(forHTTPHeaderField: "Retry-After")) }
        self.context = context
    }

    public var errorDescription: String? {
        "\(context): HTTP \(statusCode)"
    }

    /// `Retry-After` as seconds, or as an HTTP date.
    static func parseRetryAfter(_ value: String?, now: Date = Date()) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }
}

public struct GmailRetryPolicy: Sendable {
    public enum Classification: Equatable, Sendable {
        /// Worth another try, optionally after the server's `Retry-After`.
        case transient(retryAfter: TimeInterval?)
        /// This message can't be loaded (deleted, malformed): skip it.
        case skippable
        /// Auth or cancellation: stop and let the caller handle it.
        case fatal
    }

    public var maxAttempts: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    /// Longest `Retry-After` honoured, so one message can't stall a sync for minutes.
    public var maxRetryAfter: TimeInterval

    public static let standard = GmailRetryPolicy(maxAttempts: 3, baseDelay: 0.5, maxDelay: 4, maxRetryAfter: 10)

    public init(maxAttempts: Int, baseDelay: TimeInterval, maxDelay: TimeInterval, maxRetryAfter: TimeInterval) {
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.maxRetryAfter = maxRetryAfter
    }

    public static func classify(_ error: Error) -> Classification {
        if error is CancellationError { return .fatal }
        if let http = error as? GmailHTTPError {
            switch http.statusCode {
            case 401, 403: return .fatal
            case 429, 500, 502, 503, 504: return .transient(retryAfter: http.retryAfter)
            case 408: return .transient(retryAfter: nil)
            default: return .skippable
            }
        }
        if let gmail = error as? GmailAPIError {
            switch gmail {
            case .noToken, .notAuthenticated, .tokenExpired, .tokenRefreshFailed, .signInFailed, .configurationError:
                return .fatal
            case .apiError(let text):
                // Older call sites still describe rate limits in text.
                if text.contains("429") || text.contains("Rate Limit") { return .transient(retryAfter: nil) }
                return .skippable
            case .invalidURL:
                return .skippable
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .cancelled:
                return .fatal
            case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
                 .cannotFindHost, .dnsLookupFailed, .resourceUnavailable, .badServerResponse:
                return .transient(retryAfter: nil)
            default:
                return .skippable
            }
        }
        return .skippable
    }

    /// Delay before retry number `retry` (1 = first retry): exponential with jitter, or the server's Retry-After.
    public func delay(beforeRetry retry: Int, retryAfter: TimeInterval?, jitter: Double = Double.random(in: 0...1)) -> TimeInterval {
        if let retryAfter {
            return min(retryAfter, maxRetryAfter)
        }
        let exponential = baseDelay * pow(2, Double(max(retry - 1, 0)))
        let jittered = exponential * (0.5 + jitter * 0.5)
        return min(jittered, maxDelay)
    }

    /// Runs `operation`, retrying transient failures. Throws the last error when attempts run out.
    public func run<T>(
        sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        _ operation: () async throws -> T
    ) async throws -> T {
        var attempt = 1
        while true {
            do {
                return try await operation()
            } catch {
                guard attempt < maxAttempts, case .transient(let retryAfter) = Self.classify(error) else {
                    throw error
                }
                try await sleep(delay(beforeRetry: attempt, retryAfter: retryAfter))
                attempt += 1
            }
        }
    }
}

/// Fetches many Gmail messages with limited concurrency, retrying transient failures per message
/// and skipping those that still fail. An auth failure ends the whole fetch.
public enum GmailBatchFetch {
    public struct Result<T: Sendable>: Sendable {
        public var items: [T]
        public var skippedIds: [String]
    }

    public static func fetch<T: Sendable>(
        ids: [String],
        maxConcurrent: Int = 5,
        pauseBetweenChunks: TimeInterval = 0.1,
        policy: GmailRetryPolicy = .standard,
        label: String = "message",
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        _ fetchOne: @escaping @Sendable (String) async throws -> T
    ) async throws -> Result<T> {
        var items: [T] = []
        var skipped: [String] = []

        for chunkStart in stride(from: 0, to: ids.count, by: max(maxConcurrent, 1)) {
            let chunk = Array(ids[chunkStart..<min(chunkStart + max(maxConcurrent, 1), ids.count)])
            let outcomes = try await withThrowingTaskGroup(of: (String, T?).self) { group in
                for id in chunk {
                    group.addTask {
                        do {
                            return (id, try await policy.run(sleep: sleep) { try await fetchOne(id) })
                        } catch {
                            if GmailRetryPolicy.classify(error) == .fatal { throw error }
                            return (id, nil)
                        }
                    }
                }
                var collected: [(String, T?)] = []
                for try await outcome in group { collected.append(outcome) }
                return collected
            }
            for (id, item) in outcomes {
                if let item { items.append(item) } else { skipped.append(id) }
            }
            if chunkStart + maxConcurrent < ids.count, pauseBetweenChunks > 0 {
                try await sleep(pauseBetweenChunks)
            }
        }

        if !skipped.isEmpty {
            logWarning("Skipped \(skipped.count) of \(ids.count) \(label)s Gmail couldn't return after retries: \(skipped.prefix(5).joined(separator: ", "))", category: "Gmail")
        }
        return Result(items: items, skippedIds: skipped)
    }
}

/// Plain decoded JSON values; safe to hand between the batch fetch's tasks.
extension GmailMessage: @unchecked Sendable {}
