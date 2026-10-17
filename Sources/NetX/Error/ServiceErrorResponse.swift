//
//  ServiceErrorResponse.swift
//  NetX
//
//  Created by Mapelli, Andrea Maria on 20/09/22.
//

import Foundation

/// Common error envelopes returned by backends. Every field is optional so that the decoder accepts any of them.
struct ServiceErrorResponse: Codable, Sendable {
    let error: Bool?
    let reason: String?
    let message: String?
    let title: String?
    let detail: String?
    let errorDescription: String?
    let exceptionCode: String?

    let sfccErrors: SFCCErrors?

    enum CodingKeys: String, CodingKey {
        case error, reason, message, title, detail, exceptionCode, sfccErrors
        case errorDescription = "error_description"
    }

    /// The most specific human readable message available.
    var bestMessage: String? {
        reason ?? message ?? errorDescription ?? detail ?? sfccErrors?.message ?? sfccErrors?.detail
    }

    var bestTitle: String? {
        title ?? sfccErrors?.title
    }
}

// MARK: - SFCCErrors
struct SFCCErrors: Codable, Sendable {
    let title, detail: String?
    let type: String?

    let errorCode, message: String?
}
