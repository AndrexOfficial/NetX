//
//  URLSessionConfiguration+NetX.swift
//  NetX
//

import Foundation

public extension URLSessionConfiguration {

    /// A `URLSessionConfiguration` tuned for API clients, enabling newer system features when available:
    /// - TLS 1.2 minimum, HTTP/2 & HTTP/3 negotiated by the system
    /// - a 20 MB / 100 MB `URLCache`
    /// - iOS 16.1+: optional DNSSEC validation (`requiresDNSSECValidation`)
    ///
    /// - Parameters:
    ///   - waitsForConnectivity: let the system hold requests until the network is available instead of failing.
    ///   - requiresDNSSECValidation: iOS 16.1+, fail requests whose DNS answers cannot be validated.
    static func netxDefault(timeoutIntervalForRequest: TimeInterval = 30,
                            timeoutIntervalForResource: TimeInterval = 300,
                            waitsForConnectivity: Bool = false,
                            allowsCellularAccess: Bool = true,
                            allowsExpensiveNetworkAccess: Bool = true,
                            allowsConstrainedNetworkAccess: Bool = true,
                            requiresDNSSECValidation: Bool = false,
                            additionalHeaders: [String: String] = [:]) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = timeoutIntervalForRequest
        configuration.timeoutIntervalForResource = timeoutIntervalForResource
        configuration.waitsForConnectivity = waitsForConnectivity
        configuration.allowsCellularAccess = allowsCellularAccess
        configuration.allowsExpensiveNetworkAccess = allowsExpensiveNetworkAccess
        configuration.allowsConstrainedNetworkAccess = allowsConstrainedNetworkAccess
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.urlCache = URLCache(memoryCapacity: 20 * 1024 * 1024, diskCapacity: 100 * 1024 * 1024, directory: nil)
        if !additionalHeaders.isEmpty {
            configuration.httpAdditionalHeaders = additionalHeaders
        }
        if #available(iOS 16.1, *) {
            configuration.requiresDNSSECValidation = requiresDNSSECValidation
        }
        return configuration
    }
}
