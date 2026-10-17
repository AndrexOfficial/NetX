//
//  RequestInterceptor.swift
//  NetX
//

import Foundation

/// Middleware hooked into every request performed by ``URLRequestClient``.
///
/// Typical uses: signing requests, injecting tracing headers, analytics, custom logging.
/// All methods have empty default implementations.
public protocol RequestInterceptor: Sendable {
    /// Called before the request is sent (and again after a token refresh). Return the request to send.
    func adapt(_ request: URLRequest, for router: APIConfiguration) async throws -> URLRequest
    /// Called when a request completes successfully (including cache hits).
    func didReceive(_ response: NetXResponse, for router: APIConfiguration) async
    /// Called when a request ultimately fails (after retries).
    func didFail(with error: NetXError, for router: APIConfiguration) async
}

public extension RequestInterceptor {
    func adapt(_ request: URLRequest, for router: APIConfiguration) async throws -> URLRequest { request }
    func didReceive(_ response: NetXResponse, for router: APIConfiguration) async {}
    func didFail(with error: NetXError, for router: APIConfiguration) async {}
}

/// Interceptor built from closures.
public struct ClosureInterceptor: RequestInterceptor {
    public typealias Adapter = @Sendable (URLRequest, APIConfiguration) async throws -> URLRequest
    public typealias ResponseHandler = @Sendable (NetXResponse, APIConfiguration) async -> Void
    public typealias FailureHandler = @Sendable (NetXError, APIConfiguration) async -> Void

    private let adapter: Adapter?
    private let responseHandler: ResponseHandler?
    private let failureHandler: FailureHandler?

    public init(adapt: Adapter? = nil, didReceive: ResponseHandler? = nil, didFail: FailureHandler? = nil) {
        self.adapter = adapt
        self.responseHandler = didReceive
        self.failureHandler = didFail
    }

    public func adapt(_ request: URLRequest, for router: APIConfiguration) async throws -> URLRequest {
        guard let adapter else { return request }
        return try await adapter(request, router)
    }

    public func didReceive(_ response: NetXResponse, for router: APIConfiguration) async {
        await responseHandler?(response, router)
    }

    public func didFail(with error: NetXError, for router: APIConfiguration) async {
        await failureHandler?(error, router)
    }
}
