//
//  RetryPolicy.swift
//  NetX
//

import Foundation

/// Exponential back-off retry policy with jitter.
///
/// Delay for retry `n` (0-based) is `min(baseDelay * multiplier^n, maxDelay)` ± `jitter`.
/// A `Retry-After` header, when present and honored, replaces the computed delay (capped to ``maxRetryAfter``).
public struct RetryPolicy: Sendable, Hashable {
    /// Maximum number of retries after the first attempt. `0` disables retries.
    public var maxRetries: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    public var multiplier: Double
    /// Fraction (0...1) of the computed delay used as random jitter, to avoid thundering herds.
    public var jitter: Double
    public var retryableStatusCodes: Set<Int>
    public var retryableURLErrorCodes: Set<URLError.Code>
    /// `POST` / `PATCH` are not retried unless this is `true` (they are not idempotent).
    public var retriesNonIdempotentMethods: Bool
    public var honorsRetryAfterHeader: Bool
    public var maxRetryAfter: TimeInterval

    public static let defaultRetryableStatusCodes: Set<Int> = [408, 425, 429, 500, 502, 503, 504]

    public static let defaultRetryableURLErrorCodes: Set<URLError.Code> = [
        .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
        .resourceUnavailable, .badServerResponse
    ]

    public init(maxRetries: Int = 3,
                baseDelay: TimeInterval = 0.5,
                maxDelay: TimeInterval = 15,
                multiplier: Double = 2,
                jitter: Double = 0.25,
                retryableStatusCodes: Set<Int> = RetryPolicy.defaultRetryableStatusCodes,
                retryableURLErrorCodes: Set<URLError.Code> = RetryPolicy.defaultRetryableURLErrorCodes,
                retriesNonIdempotentMethods: Bool = false,
                honorsRetryAfterHeader: Bool = true,
                maxRetryAfter: TimeInterval = 60) {
        self.maxRetries = max(0, maxRetries)
        self.baseDelay = max(0, baseDelay)
        self.maxDelay = max(0, maxDelay)
        self.multiplier = max(1, multiplier)
        self.jitter = min(1, max(0, jitter))
        self.retryableStatusCodes = retryableStatusCodes
        self.retryableURLErrorCodes = retryableURLErrorCodes
        self.retriesNonIdempotentMethods = retriesNonIdempotentMethods
        self.honorsRetryAfterHeader = honorsRetryAfterHeader
        self.maxRetryAfter = maxRetryAfter
    }

    /// No retries at all.
    public static let none = RetryPolicy(maxRetries: 0)
    /// 3 retries, 0.5s base delay, exponential with 25% jitter.
    public static let `default` = RetryPolicy()
    /// 5 quick retries for flaky networks.
    public static let aggressive = RetryPolicy(maxRetries: 5, baseDelay: 0.25, maxDelay: 8)

    public func allowsRetry(of method: HttpMethod) -> Bool {
        method.isIdempotent || retriesNonIdempotentMethods
    }

    public func shouldRetry(statusCode: Int, attempt: Int, method: HttpMethod) -> Bool {
        attempt < maxRetries && allowsRetry(of: method) && retryableStatusCodes.contains(statusCode)
    }

    public func shouldRetry(error: any Error, attempt: Int, method: HttpMethod) -> Bool {
        attempt < maxRetries && allowsRetry(of: method) && isRetryable(error)
    }

    public func isRetryable(_ error: any Error) -> Bool {
        if let urlError = error as? URLError {
            return retryableURLErrorCodes.contains(urlError.code)
        }
        if let netx = error as? NetXError {
            switch netx.reason {
            case .timeout?:
                return retryableURLErrorCodes.contains(.timedOut)
            case .networkError(let inner)?, .genericFailed(let inner, _)?:
                return isRetryable(inner)
            default:
                return false
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return retryableURLErrorCodes.contains(URLError.Code(rawValue: nsError.code))
        }
        return false
    }

    /// Delay before retry number `attempt` (0-based).
    public func delay(forAttempt attempt: Int,
                      retryAfter: TimeInterval? = nil,
                      randomizer: (ClosedRange<Double>) -> Double = { Double.random(in: $0) }) -> TimeInterval {
        if honorsRetryAfterHeader, let retryAfter, retryAfter > 0 {
            return min(retryAfter, maxRetryAfter)
        }
        let exponential = baseDelay * pow(multiplier, Double(max(0, attempt)))
        let capped = min(exponential, maxDelay)
        guard jitter > 0, capped > 0 else { return capped }
        let spread = capped * jitter
        return max(0, capped + randomizer(-spread...spread))
    }

    /// `Duration` flavoured variant for iOS 16+ clocks.
    @available(iOS 16, *)
    public func delayDuration(forAttempt attempt: Int, retryAfter: TimeInterval? = nil) -> Duration {
        .seconds(delay(forAttempt: attempt, retryAfter: retryAfter))
    }

    /// Parses a `Retry-After` header: either a number of seconds or an HTTP-date.
    public static func parseRetryAfter(_ value: String?, now: Date = Date()) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value) {
            return max(0, seconds)
        }
        if let date = httpDateFormatter.date(from: value) {
            return max(0, date.timeIntervalSince(now))
        }
        return nil
    }

    // DateFormatter is thread-safe for parsing; the instance is immutable after creation.
    private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()
}
