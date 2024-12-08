//
//  ErrorHandler.swift
//  CYCL-e Around
//
//  Created by Mapelli, Andrea Maria on 20/09/22.
//

import Foundation

public enum ErrorHandler: Error {

    public enum NetworkFailureReason {
        case applicativeFailureString(message: String, statusCode: String)
        case applicativeFailureInt(message: String, statusCode: Int)
        case genericFailed(error: Error, statusCode: Int)
        case serviceError(title: String, message: String, statusCode: Int?, exceptionCode: String?)
        case genericNetworkFailure
        case badUrl
        case missingData
        case expiredToken
        case missingOldToken
        case connectionAbsent
        case invalidParameters(Error)
        case jsonParsingError(Error)
        case networkError(Error)
        case missingMultipartData
    }

    case generic(message: String)
    case networkFailed(reason: NetworkFailureReason)
}

// MARK: - Error Booleans

extension ErrorHandler {

    public var isGenericError: Bool {
        if case .generic = self { return true }
        return false
    }

    public var isConnectionAbsent: Bool {
        switch self {
        case .networkFailed(let reason):
            return reason.isConnectionAbsent
        default:
            return false
        }
    }
}

// MARK: - Error Description

extension ErrorHandler: LocalizedError {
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
            // return reason.description
            return reason.description
        }
    }
}

extension ErrorHandler.NetworkFailureReason {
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
        case .invalidParameters(let error), .jsonParsingError(let error), .networkError(let error):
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
        default:
            return "app_failure_generic_error".localized
        }
    }
}

// MARK: - Error Codes

extension ErrorHandler: CustomNSError {

    public static var errorDomain: String = "com.pirelli.error"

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

extension ErrorHandler.NetworkFailureReason {

    public var isConnectionAbsent: Bool {
        switch self {
        case .genericFailed(let error, _):
            return Int((error as NSError).code) == NSURLErrorNotConnectedToInternet
        case .connectionAbsent:
            return true
        default:
            return false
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
