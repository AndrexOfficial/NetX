//
//  Localization.swift
//  NetX
//

import Foundation

/// Looks up user-facing strings in the host app's main bundle (so apps can localize them)
/// and falls back to built-in English copy when a key is missing.
enum L10n {
    static let fallbacks: [String: String] = [
        "alert_title": "Error",
        "no_internet_connection": "No internet connection. Check your network and try again.",
        "app_failure_generic_error": "Something went wrong. Please try again.",
        "expired_jwt_token": "Your session has expired. Please sign in again.",
        "missing_old_token": "Missing authentication token.",
        "request_cancelled": "The request was cancelled.",
        "request_timeout": "The request timed out. Please try again.",
        "rate_limited": "Too many requests. Please wait a moment and try again.",
        "bad_url": "The request URL is not valid.",
        "missing_data": "The server returned an empty response.",
        "cache_miss": "No cached response is available.",
        "stream_closed": "The connection was closed by the server."
    ]

    static func string(_ key: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: .main, value: fallbacks[key] ?? key, comment: "")
    }
}

extension String {
    var localized: String {
        L10n.string(self)
    }

    func localizedFormat(withArguments args: CVarArg...) -> String {
        String(format: self.localized, arguments: args)
    }
}
