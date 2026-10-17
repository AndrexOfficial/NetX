//
//  APIConstants.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 21/09/22.
//

import Foundation

public struct Constants: Sendable {
    public init() {}

    public func infoForKey(_ key: String) -> String? {
        return (Bundle.main.infoDictionary?[key] as? String)?
            .replacingOccurrences(of: "\\", with: "")
    }
}

public enum HTTPHeaderField: String, Sendable {
    // Common
    case authentication = "Authorization"
    case contentType = "Content-Type"
    case contentLength = "Content-Length"
    case acceptType = "Accept"
    case acceptEncoding = "Accept-Encoding"
    case acceptLanguage = "Accept-Language"
    case connection = "Connection"
    case userAgent = "User-Agent"
    case authToken = "x-auth-token"
    case apiKey = "x-api-key"
    case appLanguage = "x-app-language"
    // Caching
    case cacheControl = "Cache-Control"
    case etag = "ETag"
    case lastModified = "Last-Modified"
    case ifNoneMatch = "If-None-Match"
    case ifModifiedSince = "If-Modified-Since"
    case retryAfter = "Retry-After"
    // Streaming
    case lastEventID = "Last-Event-ID"
}

// HTTP Values
public enum ContentType: String, Sendable {
    case formUrlEncoded = "application/x-www-form-urlencoded"
    case json = "application/json"
    case javascript = "application/javascript"
    case pdf = "application/pdf"
    case gzip = "application/gzip"
    case graphql = "application/graphql"
    case zip = "application/zip"
    case xml = "application/xml"
    case octetStream = "application/octet-stream"
    case plainText = "text/plain"
    case eventStream = "text/event-stream"
    case multipartFormData = "multipart/form-data"
}

public enum AcceptType: String, Sendable {
    case anyType = "*/*"
    case json = "application/json"
    case eventStream = "text/event-stream"
}

public enum UserAgentType: String, Sendable {
    case ios = "iOS"
    case iphone = "Apple iPhone"
    case safari = "Safari/537.36"
    case webKit = "AppleWebKit/537.36 (KHTML, like Gecko)"
}

public enum ConnectionType: String, Sendable {
    case keepAlive = "keep-alive"
    case close = "close"
}
