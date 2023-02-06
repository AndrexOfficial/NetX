//
//  MockURLProtocol.swift
//  NetworkManagerAsyncAwaitTests
//
//  Created by Mapelli, Andrea Maria on 28/09/22.
//

import Foundation
@testable import NetX

class MockURLProtocol: URLProtocol {
    
    /// A handler that returns `HTTPURLResponse` and `Data` with given `URLRequest`
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    
    /// Intercepts a request with the one given on `requestInterceptor`.
    ///
    /// ```
    /// MockURLProtocol.requestInterceptor = enum based on APIConfiguration protocol
    /// ```
    ///
    /// - Parameters:
    ///   enum based on `APIConfiguration` protocol: Required if wants to intercept a request
    ///
    static var requestInterceptor: APIConfiguration? = nil
    
    override class func canInit(with request: URLRequest) -> Bool {
        return true
    }
    
    override class func canInit(with task: URLSessionTask) -> Bool {
        return true
    }
    
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        // Here you can intercept and modify a URLRequest
        if let requestInterceptorSafe = requestInterceptor {
            let computedURLRequest = createURLRequest(router: requestInterceptorSafe)
            switch computedURLRequest {
            case .success(let urlRequestObject):
                return urlRequestObject
            case .failure:
                return request
            }
        } else {
            return request
        }
    }
    
    override func startLoading() {
        guard let handler = MockURLProtocol.requestHandler else { return }
        
        do {
            let (response, data) = try handler(request)
            
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    
    override func stopLoading() {
        MockURLProtocol.requestInterceptor = nil
    }
}

extension MockURLProtocol {
    private static func createURLRequest(router: APIConfiguration) -> Result<URLRequest, ErrorHandler> {
        guard let baseURL = URL(string: router.baseURL.description) else {
            return (.failure(.networkFailed(reason: .badUrl)))
        }
        
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        
        if let path = router.path {
            components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        }
        
        if let encodedPath = router.encodedPath {
            components?.percentEncodedPath.append(encodedPath)
        }
        
        if let parameters = router.urlParameters {
            components?.queryItems = parameters.sorted { $0.0 < $1.0 }.map { URLQueryItem(name: $0.key, value: $0.value) }
            let percentEncodedQuery = components?.percentEncodedQuery
            components?.percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        
        guard let url = components?.url else {
            return (.failure(ErrorHandler.networkFailed(reason: .genericNetworkFailure)))
        }
        
        var urlRequest = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 30)
        urlRequest.httpMethod = router.urlMethod.rawValue
        
        if let body = router.body {
            do {
                urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
            } catch {
                return (.failure(.networkFailed(reason: .jsonParsingError(error))))
            }
        }
        
        if let encodedBody = router.encodedBody {
            var requestBodyComponents = URLComponents()
            requestBodyComponents.setQueryItems(with: encodedBody)
            urlRequest.httpBody = requestBodyComponents.query?.data(using: .utf8)
        }
        
        if let bodyAsData = router.bodyAsData {
            urlRequest.httpBody = bodyAsData
        }
        
        router.commonHeaders?.forEach({ (key, value) in
            urlRequest.setValue(value, forHTTPHeaderField: key)
        })
        
        router.customHeaders?.forEach { (field, value) in
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        
        return .success(urlRequest)
    }
}
