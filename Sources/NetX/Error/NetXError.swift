//
//  NetXError.swift
//  NetX
//
//  Created by Mapelli, Andrea Maria on 20/09/22.
//

import Foundation

/// The single error type thrown by every NetX API.
///
/// `ErrorHandler` is kept as a type alias for source compatibility with NetX 0.1.x.
public enum NetXError: Error, Sendable {

    public enum NetworkFailureReason: Sendable {
        case applicativeFailureString(message: String, statusCode: String)
        case applicativeFailureInt(message: String, statusCode: Int)
        case genericFailed(error: any Error, statusCode: Int)
        case serviceError(title: String, message: String, statusCode: Int?, exceptionCode: String?)
        case genericNetworkFailure
        case badUrl
        case missingData
        case expiredToken
        case missingOldToken
        case connectionAbsent
        case invalidParameters(any Error)
        case jsonParsingError(any Error)
        case networkError(any Error)
        case missingMultipartData
        /// The surrounding `Task` was cancelled.
        case cancelled
        /// The request exceeded its timeout.
        case timeout
        /// The server answered with a status code outside ``APIConfiguration/successStatusCodes`` and no readable error payload.
        case unacceptableStatusCode(statusCode: Int, data: Data?)
        /// `429 Too Many Requests` (retries exhausted). `retryAfter` is taken from the `Retry-After` header when present.
        case rateLimited(retryAfter: TimeInterval?, statusCode: Int)
        /// ``APIConfiguration/encodableBody`` could not be encoded.
        case encodingError(any Error)
        /// ``ResponseCachePolicy/cacheOnly`` found nothing in the cache.
        case cacheMiss
        /// A stream (SSE / WebSocket) was closed before producing a value.
        case streamClosed
    }

    case generic(message: String)
    case networkFailed(reason: NetworkFailureReason)
}

/// Source-compatibility alias for NetX 0.1.x code.
public typealias ErrorHandler = NetXError

// MARK: - Error Booleans

extension NetXError {

    public var isGenericError: Bool {
        if case .generic = self { return true }
        return false
    }

    public var reason: NetworkFailureReason? {
        if case .networkFailed(let reason) = self { return reason }
        return nil
    }

    public var isConnectionAbsent: Bool {
        reason?.isConnectionAbsent ?? false
    }

    public var isCancelled: Bool {
        if case .cancelled = reason { return true }
        if case .networkError(let error) = reason, (error as? URLError)?.code == .cancelled { return true }
        return false
    }

    public var isTimeout: Bool {
        if case .timeout = reason { return true }
        if case .networkError(let error) = reason, (error as? URLError)?.code == .timedOut { return true }
        return false
    }

    public var isUnauthorized: Bool {
        if case .expiredToken = reason { return true }
        return statusCode == 401
    }

    /// `true` when retrying the same request later could succeed (timeouts, 5xx, 429, flaky transport).
    public var isRetryable: Bool {
        guard let reason else { return false }
        switch reason {
        case .timeout, .rateLimited:
            return true
        case .unacceptableStatusCode(let code, _):
            return code == 408 || (500...599).contains(code)
        case .serviceError(_, _, let code, _):
            guard let code else { return false }
            return code == 408 || code == 429 || (500...599).contains(code)
        case .networkError(let error), .genericFailed(let error, _):
            guard let urlError = error as? URLError else { return false }
            return RetryPolicy.default.retryableURLErrorCodes.contains(urlError.code)
        default:
            return false
        }
    }

    /// HTTP status code associated with the failure, when known.
    public var statusCode: Int? {
        reason?.statusCode
    }

    /// Raw server payload associated with the failure, when available.
    public var responseData: Data? {
        if case .unacceptableStatusCode(_, let data) = reason { return data }
        return nil
    }

    /// The wrapped system error (`URLError`, `DecodingError`, ...), when any.
    public var underlyingError: (any Error)? {
        guard let reason else { return nil }
        switch reason {
        case .genericFailed(let error, _), .invalidParameters(let error), .jsonParsingError(let error),
             .networkError(let error), .encodingError(let error):
            return error
        default:
            return nil
        }
    }
}

// MARK: - Mapping

extension NetXError {

    /// Normalizes any error into a `NetXError`.
    public static func map(_ error: any Error) -> NetXError {
        if let netx = error as? NetXError { return netx }
        if error is CancellationError { return .networkFailed(reason: .cancelled) }
        if let urlError = error as? URLError { return map(urlError) }
        if let decoding = error as? DecodingError { return .networkFailed(reason: .jsonParsingError(decoding)) }
        if let encoding = error as? EncodingError { return .networkFailed(reason: .encodingError(encoding)) }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return map(URLError(URLError.Code(rawValue: nsError.code)))
        }
        return .networkFailed(reason: .genericFailed(error: error, statusCode: nsError.code))
    }

    public static func map(_ urlError: URLError) -> NetXError {
        switch urlError.code {
        case .cancelled:
            return .networkFailed(reason: .cancelled)
        case .timedOut:
            return .networkFailed(reason: .timeout)
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return .networkFailed(reason: .connectionAbsent)
        default:
            return .networkFailed(reason: .networkError(urlError))
        }
    }
}

// MARK: - Error Description

extension NetXError: LocalizedError {
    public var errorTitle: String? {
        switch self {
        case .networkFailed(let reason):
            return reason.title
        default:
            return "alert_title".localized
        }
    }

    public var errorDescription: String? {
        switch self {
        case .generic(let message):
            return message
        case .networkFailed(let reason):
            return reason.description
        }
    }
}

extension NetXError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .generic(let message):
            return "NetXError.generic(\(message))"
        case .networkFailed(let reason):
            return "NetXError.networkFailed(\(reason.debugName)) - \(reason.description)"
        }
    }
}

extension NetXError.NetworkFailureReason {
    var title: String {
        switch self {
        case .serviceError(let title, _, _, _):
            return title
        default:
            return "alert_title".localized
        }
    }

    var description: String {
        switch self {
        case .applicativeFailureString(let message, _):
            return message
        case .applicativeFailureInt(let message, _):
            return message
        case .invalidParameters(let error), .jsonParsingError(let error), .networkError(let error), .encodingError(let error):
            return error.localizedDescription
        case .serviceError(_, let message, _, _):
            return message
        case .connectionAbsent:
            return "no_internet_connection".localized
        case .genericNetworkFailure:
            return "app_failure_generic_error".localized
        case .expiredToken:
            return "expired_jwt_token".localized
        case .missingOldToken:
            return "missing_old_token".localized
        case .cancelled:
            return "request_cancelled".localized
        case .timeout:
            return "request_timeout".localized
        case .rateLimited:
            return "rate_limited".localized
        case .badUrl:
            return "bad_url".localized
        case .missingData:
            return "missing_data".localized
        case .cacheMiss:
            return "cache_miss".localized
        case .streamClosed:
            return "stream_closed".localized
        default:
            return "app_failure_generic_error".localized
        }
    }

    var debugName: String {
        switch self {
        case .applicativeFailureString: return "applicativeFailureString"
        case .applicativeFailureInt: return "applicativeFailureInt"
        case .genericFailed: return "genericFailed"
        case .serviceError: return "serviceError"
        case .genericNetworkFailure: return "genericNetworkFailure"
        case .badUrl: return "badUrl"
        case .missingData: return "missingData"
        case .expiredToken: return "expiredToken"
        case .missingOldToken: return "missingOldToken"
        case .connectionAbsent: return "connectionAbsent"
        case .invalidParameters: return "invalidParameters"
        case .jsonParsingError: return "jsonParsingError"
        case .networkError: return "networkError"
        case .missingMultipartData: return "missingMultipartData"
        case .cancelled: return "cancelled"
        case .timeout: return "timeout"
        case .unacceptableStatusCode(let code, _): return "unacceptableStatusCode(\(code))"
        case .rateLimited: return "rateLimited"
        case .encodingError: return "encodingError"
        case .cacheMiss: return "cacheMiss"
        case .streamClosed: return "streamClosed"
        }
    }
}

// MARK: - Error Codes

extension NetXError: CustomNSError {

    public static var errorDomain: String { "com.netx.error" }

    public var errorCode: Int { errorCodeInt }

    public var errorUserInfo: [String: Any] {
        var info: [String: Any] = [NSLocalizedDescriptionKey: errorDescription ?? ""]
        if let underlyingError {
            info[NSUnderlyingErrorKey] = underlyingError
        }
        return info
    }

    public var errorCodeInt: Int {
        switch self {
        case .generic(let message):
            return message.hashValue
        case .networkFailed(let reason):
            return reason.errorCodeInt
        }
    }

    public var errorCodeString: String {
        switch self {
        case .networkFailed(let reason):
            return reason.errorCodeString
        default:
            return ""
        }
    }
}

extension NetXError.NetworkFailureReason {

    public var isConnectionAbsent: Bool {
        switch self {
        case .genericFailed(let error, _), .networkError(let error):
            return (error as NSError).code == NSURLErrorNotConnectedToInternet
        case .connectionAbsent:
            return true
        default:
            return false
        }
    }

    public var statusCode: Int? {
        switch self {
        case .genericFailed(_, let statusCode):
            return statusCode
        case .applicativeFailureInt(_, let statusCode):
            return statusCode
        case .applicativeFailureString(_, let statusCode):
            return Int(statusCode)
        case .serviceError(_, _, let statusCode, _):
            return statusCode
        case .unacceptableStatusCode(let statusCode, _):
            return statusCode
        case .rateLimited(_, let statusCode):
            return statusCode
        case .expiredToken:
            return 401
        default:
            return nil
        }
    }

    var errorCodeInt: Int {
        switch self {
        case .genericFailed(_, let statusCode):
            return statusCode
        case .genericNetworkFailure:
            return description.hashValue
        case .applicativeFailureInt(_, let statusCode):
            return statusCode
        case .serviceError(_, _, let statusCode, _):
            return statusCode ?? 500
        case .unacceptableStatusCode(let statusCode, _):
            return statusCode
        case .rateLimited(_, let statusCode):
            return statusCode
        case .timeout:
            return NSURLErrorTimedOut
        case .cancelled:
            return NSURLErrorCancelled
        case .connectionAbsent:
            return NSURLErrorNotConnectedToInternet
        case .networkError(let error):
            return (error as NSError).code
        default:
            return 0
        }
    }

    var errorCodeString: String {
        switch self {
        case .applicativeFailureString(_, let statusCode):
            return statusCode
        default:
            return ""
        }
    }
}
