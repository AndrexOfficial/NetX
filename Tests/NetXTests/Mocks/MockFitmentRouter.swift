//
//  MockFitmentRouter.swift
//  NetworkManagerAsyncAwaitTests
//
//  Created by Mapelli, Andrea Maria on 03/10/22.
//

import Foundation
import UIKit
import NetX

enum MockFitmentRouter: APIConfiguration {

    case getFitment(car: String) //IT_0019_ALFAROMEO_MITO
    case mockedServer(path: String)
    
    var baseURL: String {
        switch self {
        case .mockedServer:
            return PirelliBaseURL.mockPostmanServer.description
        default:
            return PirelliBaseURL.techChallenge.description
        }
    }
    
    var path: String? {
        switch self {
        case .mockedServer(let path):
            return "\(path)"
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
        default:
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
        switch self {
        case .getFitment:
            return true
        default:
            return false
        }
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
//        let mockedRefreshTokenResponse = try await FitmentClient().mockedServer(path: "refreshToken")
//        let jsonDecoder = JSONDecoder()
//        jsonDecoder.dateDecodingStrategy = .formatted(.iso8601Full)
//        let decodedObject = try jsonDecoder.decode(RefreshTokenResponse.self, from: mockedRefreshTokenResponse)
//        return decodedObject.success ?? false
//    }
    
}
