//
//  AuthorizationScheme.swift
//  NetX
//

import Foundation

/// Describes how ``APIConfiguration/authToken`` is rendered inside the `Authorization` header.
public enum AuthorizationScheme: Sendable, Hashable {
    /// `Authorization: Bearer <token>` (default).
    case bearer
    /// `Authorization: Basic <token>`. The token must already be base64 encoded.
    case basic
    /// The token is sent verbatim, without any prefix.
    case raw
    /// `Authorization: <prefix> <token>`.
    case custom(prefix: String)

    /// The header value for the given token.
    public func headerValue(for token: String) -> String {
        switch self {
        case .bearer:
            return "Bearer \(token)"
        case .basic:
            return "Basic \(token)"
        case .raw:
            return token
        case .custom(let prefix):
            return prefix.isEmpty ? token : "\(prefix) \(token)"
        }
    }
}
