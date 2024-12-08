//
//  FitmentRouter.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 22/09/22.
//

import Foundation
@testable import NetX

enum FitmentRouter: APIConfiguration {
    
    case getFitment(car: String) //IT_0019_ALFAROMEO_MITO
    
    var baseURL: String {
        switch self {
        default:
            return PirelliBaseURL.techChallenge.description
        }
    }
    
    var path: String? {
        switch self {
        case .getFitment(let car):
            return "tyres/\(car)"
        }
    }
    
    var encodedPath: String? {
        switch self {
        default:
            return nil
        }
    }
    
    var needAuth: Bool {
        switch self {
        default:
            return false
        }
    }
    
    var successStatusCodes: [Int] {
        let array = Array(200..<300)
        switch self {
        default:
            return array
        }
    }
    
    // MARK: - HTTP Headers
    
    var commonHeaders: [String: String]? {
        PirelliCommonHeaders.defaultConfig.headers
    }
    
    var customHeaders: [(String, String)]? {
        switch self {
        default:
            return nil
        }
    }
    
    // MARK: - URL Request Constants
    
    var urlParameters: [String : String]? {
        switch self {
        default:
            return nil
        }
    }
    
    // MARK: HPPT Body Constants
    
    var body: [String : Any]? {
        switch self {
        default:
            return nil
        }
    }
    
    var multipartFormDataBody: MultipartFormData? {
        switch self {
        default:
            return nil
        }
    }
    
    var encodedBody: [String : String]? {
        switch self {
        default:
            return nil
        }
    }
    
    var bodyAsData: Data? {
        switch self {
        default:
            return nil
        }
    }
    
    // MARK: URL Method
    
    var urlMethod: HttpMethod {
        switch self {
        case .getFitment:
            return .get
        }
    }
    
    var loaderLottieConfig: (loaderName: String, backgroundDimming: Bool)? {
        return ("diablo_loader", true)
    }
    
    var authToken: String? {
        return "TEST-JWT"
    }
    
    func setAuthToken(token: String?) {
        //
    }
    
    func isTokenValid(token: String?) -> Bool {
        return true
    }
    
    var needsURLEncoding: Bool {
        switch self {
        default:
            return true
        }
    }
    
    var needsToPrintLogs: Bool {
        return true
    }
    
//    func refreshToken(oldToken: String?) async throws -> Bool {
//        return (.failure(ErrorHandler.generic(message: "DEFAULT Implementation - refresh token")))
//    }
    
}
