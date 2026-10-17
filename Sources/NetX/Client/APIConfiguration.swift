//
//  APIConfiguration.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 21/09/22.
//

import Foundation

/// Protocol used as template for custom enums for each API call.
///
/// If you need to make all variables as default variables, you must extend the original `APIConfiguration`
/// protocol and type with the EXACT name and spelling the variable or func you want to override.
///
/// Example:
/// ```swift
/// extension APIConfiguration {
///     var urlMethod: HttpMethod { .get }
///
///     func refreshToken(oldToken: String?) async throws -> Bool {
///         try await AuthService.shared.refresh()
///     }
/// }
/// ```
///
/// Conforming types must be `Sendable`: enums whose associated values are `Sendable` get the conformance for free.
public protocol APIConfiguration: Sendable {
    var baseURL: String { get }
    var path: String? { get }
    /// Raw, already percent-encoded path fragment appended after `path`.
    var encodedPath: String? { get }
    var commonHeaders: [String: String]? { get }
    var customHeaders: [(String, String)]? { get }
    /// Query parameters. Keys are sorted to produce stable URLs (and stable cache keys).
    var urlParameters: [String: String]? { get }
    /// JSON body serialized with `JSONSerialization`.
    var body: [String: Any]? { get }
    var multipartFormDataBody: MultipartFormData? { get }
    /// `application/x-www-form-urlencoded` body.
    var encodedBody: [String: String]? { get }
    /// Raw body.
    var bodyAsData: Data? { get }
    var urlMethod: HttpMethod { get }
    var needsToPrintLogs: Bool { get }
    /// When `false` the final URL keeps its characters un-escaped (only spaces are encoded). Legacy behaviour:
    /// parameter values containing `&`, `=` or `#` would be corrupted, so keep it `true` unless your server
    /// requires readable URLs.
    var needsURLEncoding: Bool { get }

    // MARK: Auth

    /// Sets the `Authorization` header using ``authToken`` and ``authorizationScheme`` (unless the header is
    /// already present in ``commonHeaders`` / ``customHeaders``).
    var needAuth: Bool { get }
    /// Current auth token. Read again after a successful ``refreshToken(oldToken:)`` to rebuild the request.
    var authToken: String? { get }

    /// Status codes accepted as success.
    var successStatusCodes: [Int] { get }

    // MARK: Loader

    /// Custom lottie config tuple in order to set the animation json name and the background dimming when the loader shows up.
    var loaderLottieConfig: (loaderName: String, backgroundDimming: Bool)? { get }

    // MARK: Custom functions

    /// Called (at most once per request, and never concurrently across requests) when the server answers `401`.
    /// Return `true` when a new token is available through ``authToken``.
    func refreshToken(oldToken: String?) async throws -> Bool
    /// Receives the `Authorization` response header of successful calls, when present.
    func setAuthToken(token: String?)
    /// When `true` a `401` is retried once as-is before attempting a refresh.
    func isTokenValid(token: String?) -> Bool
    /// Hook invoked with every successfully decoded model.
    func setCachedObject<T: Codable>(modelToCache: T, cacheId: String?)

    // MARK: - New in NetX 1.0 (all requirements below have default implementations)

    /// `Encodable` body serialized with the client's `JSONEncoder`. Takes precedence over ``encodedBody`` and ``bodyAsData``.
    var encodableBody: (any Encodable)? { get }
    /// Additional query items (allows repeated keys, e.g. `ids=1&ids=2`). Appended after ``urlParameters``.
    var urlQueryItems: [URLQueryItem]? { get }
    /// How ``authToken`` is rendered in the `Authorization` header. Default: `.bearer`.
    var authorizationScheme: AuthorizationScheme { get }
    /// Per-request cache policy. `nil` uses ``RequestClientConfigurator/defaultResponseCachePolicy``.
    var responseCachePolicy: ResponseCachePolicy? { get }
    /// Per-request retry policy. `nil` uses ``RequestClientConfigurator/retryPolicy``.
    var retryPolicy: RetryPolicy? { get }
    /// Per-request timeout. `nil` uses ``RequestClientConfigurator/timeoutInterval``.
    var requestTimeout: TimeInterval? { get }
}

public extension APIConfiguration {
    var encodableBody: (any Encodable)? { nil }
    var urlQueryItems: [URLQueryItem]? { nil }
    var authorizationScheme: AuthorizationScheme { .bearer }
    var responseCachePolicy: ResponseCachePolicy? { nil }
    var retryPolicy: RetryPolicy? { nil }
    var requestTimeout: TimeInterval? { nil }
}

func infoForKey(_ key: String) -> Int? {
    guard let info = (Bundle.main.infoDictionary?[key] as? String)?
            .replacingOccurrences(of: "\\", with: "") else {
        return nil
    }

    return Int(info)
}
