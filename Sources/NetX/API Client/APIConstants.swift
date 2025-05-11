//
//  APIConstants.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 21/09/22.
//

import Foundation

public struct Constants {
    public func infoForKey(_ key: String) -> String? {
        return (Bundle.main.infoDictionary?[key] as? String)?
            .replacingOccurrences(of: "\\", with: "")
    }
}

public enum HTTPHeaderField: String {
    // Common
    case authentication = "Authorization"
    case contentType = "Content-Type"
    case acceptType = "Accept"
    case connection = "Connection"
    case userAgent = "User-Agent"
    case authToken = "x-auth-token"
    case apiKey = "x-api-key"
    case appLanguage = "x-app-language"
}

// HTTP Values
public enum ContentType: String {
    case formUrlEncoded = "application/x-www-form-urlencoded"
    case json = "application/json"
    case javascript = "application/javascript"
    case pdf = "application/pdf"
    case gzip = "application/gzip"
    case graphql = "application/graphql"
    case zip = "application/zip"
    case xml = "application/xml"
}

public enum AcceptType: String {
    case anyType = "*/*"
}

public enum UserAgentType: String {
    case ios = "iOS"
    case iphone = "Apple iPhone"
    case safari = "Safari/537.36"
    case webKit = "AppleWebKit/537.36 (KHTML, like Gecko)"
}

public enum ConnectionType: String {
    case keepAlive = "keep-alive"
    case close = "close"
}
