//
//  ServiceErrorResponse.swift
//  CYCL-e Around
//
//  Created by Mapelli, Andrea Maria on 20/09/22.
//

import Foundation

struct ServiceErrorResponse: Codable {
    let error: Bool?
    let reason: String?

    let sfccErrors: SFCCErrors?
}

// MARK: - SFCCErrors
struct SFCCErrors: Codable {
    let title, detail: String?
    let type: String?

    let errorCode, message: String?
}
