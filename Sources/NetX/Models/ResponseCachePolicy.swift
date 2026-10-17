//
//  ResponseCachePolicy.swift
//  NetX
//

import Foundation

/// Controls how a request interacts with the in-memory ``ResponseCache`` owned by ``URLRequestClient``.
///
/// The cache key is the explicit `cacheId` passed to `performURLRequest(_:cacheId:)` or, when `nil`,
/// a fingerprint of the request (method, URL, relevant headers and body).
public enum ResponseCachePolicy: Sendable, Hashable {
    /// Never read nor write the cache. This is the default.
    case ignore

    /// Return the cached response when it is younger than `maxAge`, otherwise load it from the network and store it.
    case cacheFirst(maxAge: TimeInterval)

    /// Always load from the network and store the result. When the network fails (transport error, offline,
    /// 5xx) a cached response younger than `maxAge` (or any age when `nil`) is returned instead of throwing.
    case networkFirst(maxAge: TimeInterval?)

    /// Conditional request: when a cached entry exists its `ETag` / `Last-Modified` validators are sent
    /// (`If-None-Match` / `If-Modified-Since`). A `304 Not Modified` answer is served from the cache.
    /// When the entry is younger than `maxAge` it is returned directly without touching the network.
    case revalidate(maxAge: TimeInterval?)

    /// Only read the cache; throws ``NetXError/NetworkFailureReason/cacheMiss`` when the entry is missing.
    case cacheOnly

    /// Whether successful responses are written to the cache.
    public var storesResponses: Bool {
        switch self {
        case .ignore, .cacheOnly:
            return false
        default:
            return true
        }
    }
}
