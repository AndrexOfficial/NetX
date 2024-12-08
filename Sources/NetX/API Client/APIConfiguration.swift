//
//  APIConfiguration.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 21/09/22.
//

import Foundation

/// Protocol used as template for custom enums for each API call
///
/// If you need to make all variables as default variables, you must extend the original `APIConfiguration` protocol and type with the EXACT name and spelling the variable or func you want to override.
///
/// Example:
/// ```
/// extension APIConfiguration {
///  var urlMethod: HttpMethod {
///    .get
///   }
///
/// func refreshToken(oldToken: String?) async throws -> Result<Bool, ErrorHandler> {
///    return (.failure(ErrorHandler.generic(message: "Refresh Token from VC")))
///   }
/// }
/// ```
///
public protocol APIConfiguration {
    var baseURL: String { get }
    var path: String? { get }
    var encodedPath: String? { get }
    var commonHeaders: [String: String]? { get }
    var customHeaders: [(String, String)]? { get }
    var urlParameters: [String: String]? { get }
    var body: [String: Any]? { get }
    var multipartFormDataBody: MultipartFormData? { get }
    var encodedBody: [String: String]? { get }
    var bodyAsData: Data? { get }
    var urlMethod: HttpMethod { get }
    var needsToPrintLogs: Bool { get }
    var needsURLEncoding: Bool { get }
    
    // Auth
    
    /// Sets Authorization header to HTTP request and its value, authToken needs to be filled in as well
    var needAuth: Bool { get }
    /// Sets the auth token used by the APIClient in order to fill the Authorization header, needAuth needs to be set to true
    var authToken: String? { get }
    
    /// Status codes acceptance range
    var successStatusCodes: [Int] { get }
    
    // Loader
    
    /// Custom lottie config tuple in order to set the animation json name and the background dimming when the loader shows up
    var loaderLottieConfig: (loaderName: String, backgroundDimming: Bool)? { get }
    
    // Custom functions
    /// Can be used to define a custon refreshToken API call when a server throws a 401 status code
    func refreshToken(oldToken: String?) async throws -> Bool
    /// Can be used to out logic for saving the auth token from response
    func setAuthToken(token: String?)
    /// Can be used to check if token is still valid
    func isTokenValid(token: String?) -> Bool
    /// Can be used to define a custom function where to save the downloaded response body as Encodable model
    func setCachedObject<T: Codable>(modelToCache: T, cacheId: String?)
}

public enum HttpMethod: String {
    case get = "GET"
    case head = "HEAD"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
    case patch = "PATCH"
}

func infoForKey(_ key: String) -> Int? {
    guard let info = (Bundle.main.infoDictionary?[key] as? String)?
            .replacingOccurrences(of: "\\", with: "") else {
        return nil
    }
    
    return Int(info)
}
