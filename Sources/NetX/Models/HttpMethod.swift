//
//  HttpMethod.swift
//  NetX
//

import Foundation

/// HTTP methods supported by ``APIConfiguration``.
public enum HttpMethod: String, Sendable, CaseIterable, Hashable {
    case get = "GET"
    case head = "HEAD"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
    case patch = "PATCH"
    case options = "OPTIONS"

    /// Idempotent methods (RFC 9110 §9.2.2) can be retried automatically without causing duplicated side effects.
    public var isIdempotent: Bool {
        switch self {
        case .get, .head, .put, .delete, .options:
            return true
        case .post, .patch:
            return false
        }
    }

    /// Safe methods (RFC 9110 §9.2.1) never modify server state: they are eligible for response caching
    /// and for in-flight request deduplication.
    public var isSafe: Bool {
        switch self {
        case .get, .head, .options:
            return true
        default:
            return false
        }
    }
}
