//
//  URLRequestClient.swift
//  NetX
//
//  Created by Mapelli, Andrea Maria on 21/09/22.
//

import Foundation
import EventSource

public protocol URLRequestProtocol {
    func performURLRequest<T: Codable>(_ router: APIConfiguration, cacheId: String?) async throws -> T
    func performMockURLRequest<T: Codable>(jsonFileName: String) async throws -> T
    func connectToSSE(router: APIConfiguration) async throws -> (EVEvent?, Bool)
}

public actor URLRequestClient: URLRequestProtocol {
    
    public static let shared = URLRequestClient(requestClientConfigurator: RequestClientConfigurator(urlSession: .shared,
                                                                                                     needsLoader: true,
                                                                                                     needsRetry: true,
                                                                                                     retryLimit: 3,
                                                                                                     timeoutInterval: 30.0,
                                                                                                     cachePolicy: .useProtocolCachePolicy))
    
    private let requestClientConfigurator: RequestClientConfigurator
    
    /// Reachability + Init
    public init(requestClientConfigurator: RequestClientConfigurator) {
        self.requestClientConfigurator = requestClientConfigurator
        self.urlSession = requestClientConfigurator.urlSession
        
        do {
            let reachability = try Reachability()
            self.reachability = reachability
            
            // Start notifier
            try reachability.startNotifier()
            
            // Set updated blocks with weak self to avoid retain cycles
            // Using Task to bridge to actor isolation
            reachability.whenReachable = { [weak self] _ in
                Task { [weak self] in
                    await self?.setNetworkReachable(true)
                }
            }
            
            reachability.whenUnreachable = { [weak self] _ in
                Task { [weak self] in
                    await self?.setNetworkReachable(false)
                }
            }
        } catch {}
    }
    
    // Mutable state protected by actor
    private var reachability: Reachability?
    public private(set) var isNetworkReachable: Bool = true
    
    private func setNetworkReachable(_ reachable: Bool) {
        self.isNetworkReachable = reachable
    }

    // Retry
    private var retryDispatcher: [(retryCounter: Int, url: URL?)] = []
    
    // Spinner
    private var spinnerRequestsDispatcher: [URL?] = [] {
        didSet {
            guard spinnerRequestsDispatcher.isEmpty else { return }
            // Loader interaction is MainActor bound, handled internally by Loader.hide/show
            Loader.hide()
        }
    }
    
    private let urlSession: URLSession
    private var eventSource: EventSource?
    
    // Performance: Shared JSONDecoder to avoid expensive recreation.
    // Thread safety: Each actor instance has its own decoder and formatter.
    // Since actor methods are serialized, this decoder is not accessed concurrently.
    private let jsonDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        
        decoder.dateDecodingStrategy = .formatted(formatter)
        return decoder
    }()
    
    public func performURLRequest<T: Codable>(_ router: APIConfiguration, cacheId: String? = nil) async throws -> T {
        // Enforce concurrency safety by ensuring we don't start unnecessary tasks if cancelled (Swift 6 future proof)
        try Task.checkCancellation()
        
        let tmpURLRequest: URLRequest
        do {
            tmpURLRequest = try await createURLRequest(router: router)
        } catch {
            throw error
        }
        
        do {
            return try await urlRequestPerformer(urlRequest: tmpURLRequest, router: router)
        } catch {
            throw error
        }
    }
    
    private func urlRequestPerformer<T: Codable>(urlRequest: URLRequest, router: APIConfiguration) async throws -> T {
        do {
            return try await performURLRequestInternal(request: urlRequest, router: router)
        } catch {
            computeSpinner(pointUrl: urlRequest.url, router: router, computeType: .delete)
            throw error
        }
    }
    
    public func performMockURLRequest<T: Codable>(jsonFileName: String) async throws -> T {
        try await performMockURLRequestInternal(fileName: jsonFileName)
    }
    
    // MARK: - Perform remote API call
    
    private func performURLRequestInternal<T: Codable>(request: URLRequest, router: APIConfiguration, cacheId: String? = nil) async throws -> T {
        // Start request response timer
        let startTime = DispatchTime.now().uptimeNanoseconds
        
        let data: Data
        let response: URLResponse
        
        do {
            // perform asyc/await URLRequest
            (data, response) = try await urlSession.data(for: request)
        } catch {
            throw error
        }
        
        let elapsedNanoseconds = DispatchTime.now().uptimeNanoseconds - startTime
        let responseTime = TimeInterval(elapsedNanoseconds) / 1e9
        
        if router.needsToPrintLogs {
            log(for: router, response: response as? HTTPURLResponse, responseTime: responseTime, data: data, error: nil)
        }
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ErrorHandler.networkFailed(reason: .genericNetworkFailure)
        }
        
        if httpResponse.isResponseInSequence(sequence: router.successStatusCodes) {
            return try await urlRequestSuccessSanitizer(request: request, httpResponse: httpResponse, responseTime: responseTime, data: data, router: router, cacheId: cacheId)
        } else {
            // Error handling & Retry logic
            if httpResponse.statusCode == 401 {
                if checkTokenIsValid(router: router) {
                    guard requestClientConfigurator.needsRetry else {
                        throw ErrorHandler(urlResponse: response, data: data, error: ErrorHandler.networkFailed(reason: .genericNetworkFailure))
                    }
                    return try await retryLoopDispatcher(request: request, router: router)
                } else {
                    do {
                        let refreshTokenIsValid = try await performRefreshToken(router: router)
                        if refreshTokenIsValid {
                            guard requestClientConfigurator.needsRetry else {
                                throw ErrorHandler(urlResponse: response, data: data, error: ErrorHandler.networkFailed(reason: .genericNetworkFailure))
                            }
                            var requestNewHeaders = request
                            requestNewHeaders.setHeaders(from: router, isMultipartFormData: router.multipartFormDataBody != nil)
                            return try await retryLoopDispatcher(request: requestNewHeaders, router: router)
                        } else {
                            throw ErrorHandler(urlResponse: response, data: data, error: ErrorHandler.networkFailed(reason: .expiredToken))
                        }
                    } catch {
                        throw ErrorHandler(urlResponse: response, data: data, error: error)
                    }
                }
            } else if httpResponse.statusCode >= 500 {
                guard requestClientConfigurator.needsRetry else {
                    throw ErrorHandler(urlResponse: response, data: data, error: ErrorHandler.networkFailed(reason: .genericNetworkFailure))
                }
                return try await retryLoopDispatcher(request: request, router: router)
            }
            
            // fallback
            throw ErrorHandler(urlResponse: response, data: data, error: ErrorHandler.networkFailed(reason: .genericNetworkFailure))
        }
    }
    
    // MARK: - Perform mock API call
    
    private func performMockURLRequestInternal<T: Codable>(fileName: String) async throws -> T {
        let startTime = DispatchTime.now().uptimeNanoseconds
        let mockedDataResponse = try await performMockAPIFromJSON(fileName)
        let elapsedNanoseconds = DispatchTime.now().uptimeNanoseconds - startTime
        
        do {
            let decodedObject = try jsonDecoder.decode(T.self, from: mockedDataResponse)
            log(for: nil, response: nil, responseTime: TimeInterval(elapsedNanoseconds) / 1e9, data: mockedDataResponse, error: nil)
            return decodedObject
        } catch {
            log(for: nil, response: nil, responseTime: TimeInterval(elapsedNanoseconds) / 1e9, data: mockedDataResponse, error: error)
            throw ErrorHandler.networkFailed(reason: .genericNetworkFailure)
        }
    }
    
    private func urlRequestSuccessSanitizer<T: Codable>(request: URLRequest, httpResponse: HTTPURLResponse, responseTime: TimeInterval?, data: Data, router: APIConfiguration, cacheId: String? = nil) async throws -> T {
        do {
            var tmpData = data
            // Optimization: avoid data copy if not needed
            if data.isEmpty, let emptyJson = "{}".data(using: .utf8) {
                tmpData = emptyJson
            }
            
            let decodedObject = try jsonDecoder.decode(T.self, from: tmpData)
            
            // Cache any successfull request to disk.
            router.setCachedObject(modelToCache: decodedObject, cacheId: cacheId)
            
            // Compute Spinner
            computeSpinner(pointUrl: request.url, router: router, computeType: .delete)
            
            if let accessToken = httpResponse.allHeaderFields[HTTPHeaderField.authentication.rawValue] as? String {
                router.setAuthToken(token: accessToken)
            }
            
            if router.needsToPrintLogs {
                print("URLRequest created and success and completed for: \(request.url?.absoluteString ?? "no url")")
            }
            return decodedObject
        } catch {
            if router.needsToPrintLogs {
                print("• Storage • -> something wrong: \(error)")
                log(for: router, response: httpResponse, responseTime: responseTime, data: data, error: error)
            }
            throw ErrorHandler.networkFailed(reason: .jsonParsingError(error))
        }
    }
}

// MARK: Refresh Token

extension URLRequestClient {
    private func performRefreshToken(router: APIConfiguration) async throws -> Bool {
        guard let oldTokenSafe = router.authToken else {
            throw ErrorHandler.networkFailed(reason: .missingOldToken)
        }
        return try await router.refreshToken(oldToken: oldTokenSafe)
    }
    
    private func checkTokenIsValid(router: APIConfiguration) -> Bool {
        return router.isTokenValid(token: router.authToken)
    }
}

// MARK: Retry

extension URLRequestClient {
    private func retryLoopDispatcher<T: Codable>(request: URLRequest, router: APIConfiguration) async throws -> T {
        let retryCountForRequest = retryDispatcher.first(where: { $0.url == request.url })?.retryCounter ?? 0
        
        for _ in stride(from: retryCountForRequest, to: requestClientConfigurator.retryLimit, by: 1) {
            do {
                return try await retry(urlRequest: request, router: router)
            } catch {
                if router.needsToPrintLogs { print(error) }
                continue
            }
        }
        
        // final attempt
        return try await retry(urlRequest: request, router: router)
    }
    
    private func retry<T: Codable>(urlRequest: URLRequest, router: APIConfiguration, cacheId: String? = nil) async throws -> T {
        // modify or append new retry item
        computeRetryDispatcher(url: urlRequest.url, computeType: .createOrEdit)
        
        let startTime = DispatchTime.now().uptimeNanoseconds
        
        let (data, response) = try await urlSession.data(for: urlRequest)
        
        let elapsedNanoseconds = DispatchTime.now().uptimeNanoseconds - startTime
        
        if router.needsToPrintLogs {
            log(for: router, response: response as? HTTPURLResponse, responseTime: TimeInterval(elapsedNanoseconds) / 1e9, data: data, error: nil)
            print("HTTP Request Retried: \((response as? HTTPURLResponse)?.statusCode ?? 0)\nRetry count: \(retryDispatcher.first(where: { $0.url == urlRequest.url })?.retryCounter ?? 0)\nRequest: \(urlRequest.url?.description ?? "")")
        }
        
        if let httpResponse = response as? HTTPURLResponse,
           httpResponse.isResponseInSequence(sequence: router.successStatusCodes) {
            let decodedResponse: T = try await urlRequestSuccessSanitizer(request: urlRequest, httpResponse: httpResponse, responseTime: TimeInterval(elapsedNanoseconds) / 1e9, data: data, router: router)
            computeRetryDispatcher(url: urlRequest.url, computeType: .delete)
            return decodedResponse
        } else {
            throw ErrorHandler(urlResponse: response, data: data, error: ErrorHandler.networkFailed(reason: .genericNetworkFailure))
        }
    }
    
    // Actor handles synchronization, no need for locks/queues
    private func computeRetryDispatcher(url: URL?, computeType: ComputeDispatcherType) {
        guard let urlSafe = url else { return }
        
        switch computeType {
        case .createOrEdit:
            if let retryIndex = retryDispatcher.firstIndex(where: { $0.url == urlSafe }) {
                retryDispatcher[retryIndex] = (retryDispatcher[retryIndex].retryCounter + 1, urlSafe)
            } else {
                retryDispatcher.append((1, urlSafe))
            }
        case .delete:
            if let retryIndex = retryDispatcher.firstIndex(where: { $0.url == urlSafe }) {
                retryDispatcher.remove(at: retryIndex)
            }
        }
    }
}

// MARK: Spinner

extension URLRequestClient {
    private func computeSpinner(pointUrl: URL?, router: APIConfiguration, computeType: ComputeDispatcherType) {
        guard let pointUrlSafe = pointUrl else { return }
        
        switch computeType {
        case .createOrEdit:
            spinnerRequestsDispatcher.append(pointUrlSafe)
        case .delete:
            guard !spinnerRequestsDispatcher.isEmpty else { return }
            if let urlIndex = spinnerRequestsDispatcher.firstIndex(where: { $0 == pointUrlSafe }) {
                spinnerRequestsDispatcher.remove(at: urlIndex)
            }
        }
        
        // Logic to show/hide loader
        if requestClientConfigurator.needsLoader, router.loaderLottieConfig != nil {
            if !spinnerRequestsDispatcher.isEmpty {
                Loader.show(loaderLottieConfig: router.loaderLottieConfig)
            } else {
                Loader.hide()
            }
        }
    }
}


// MARK: Create URLRequest
extension URLRequestClient {
    private func createURLRequest(
        router: APIConfiguration
    ) async throws -> URLRequest {
        guard let baseURL = URL(string: router.baseURL.description) else {
            throw ErrorHandler.networkFailed(reason: .badUrl)
        }
        
        // Build URL components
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
            throw ErrorHandler.networkFailed(reason: .genericNetworkFailure)
        }
        
        // Create URLRequest
        var urlRequest = URLRequest(url: url, cachePolicy: requestClientConfigurator.cachePolicy, timeoutInterval: requestClientConfigurator.timeoutInterval)
        urlRequest.httpMethod = router.urlMethod.rawValue
        
        // Start spinner
        computeSpinner(pointUrl: urlRequest.url, router: router, computeType: .createOrEdit)
        
        // Set HTTP body
        if let multipartFormData = router.multipartFormDataBody {
            // Generate boundary for multipart requests
            let boundary = UUID().uuidString
            urlRequest.setMultipartFormDataBody(formData: multipartFormData, boundary: boundary)
            
            // Set multipart headers
            urlRequest.setHeaders(from: router, isMultipartFormData: router.multipartFormDataBody != nil, boundary: boundary)
        } else {
            if let body = router.body {
                do {
                    urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
                } catch {
                    throw ErrorHandler.networkFailed(reason: .jsonParsingError(error))
                }
            } else if let encodedBody = router.encodedBody {
                var requestBodyComponents = URLComponents()
                requestBodyComponents.setQueryItems(with: encodedBody)
                urlRequest.httpBody = requestBodyComponents.query?.data(using: .utf8)
            } else if let bodyAsData = router.bodyAsData {
                urlRequest.httpBody = bodyAsData
            }
            
            // Set standard headers
            urlRequest.setHeaders(from: router, isMultipartFormData: router.multipartFormDataBody != nil)
        }
        
        // Log details if needed
        if router.needsToPrintLogs {
            print("""
            URLRequest created for \(router.path ?? ""):
            Request Method: \(urlRequest.httpMethod ?? "")
            Request Headers: \(urlRequest.allHTTPHeaderFields?.description ?? "")
            Request Body: \(router.multipartFormDataBody != nil ? "[Multipart Form Data]" : (String(data: urlRequest.httpBody ?? Data(), encoding: .utf8) ?? ""))
            """)
        }
        
        return urlRequest
    }
}

// MARK: SEE (Stream-Event Handling)
extension URLRequestClient {

    // Method to establish SSE connection
    public func connectToSSE(router: APIConfiguration) async throws -> (EVEvent?, Bool) {
        guard let baseURL = URL(string: router.baseURL.description) else {
            throw ErrorHandler.networkFailed(reason: .badUrl)
        }
        
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        
        if let path = router.path {
            components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        }
        
        guard let url = components?.url else {
            throw ErrorHandler.networkFailed(reason: .badUrl)
        }
        
        let newUrl = url.absoluteString.removingPercentEncoding ?? ""
        var urlRequest = URLRequest(url: router.needsURLEncoding ? url : URL(string: newUrl.replacingOccurrences(of: " ", with: "%20"))!, cachePolicy: requestClientConfigurator.cachePolicy, timeoutInterval: requestClientConfigurator.timeoutInterval)
        
        // Start spinner
        computeSpinner(pointUrl: urlRequest.url, router: router, computeType: .createOrEdit)
        
        urlRequest.httpMethod = router.urlMethod.rawValue
        
        urlRequest.setHeaders(from: router, isMultipartFormData: false)
        
        // HTTP Body
        if let body = router.body {
            do {
                urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
            } catch {
                //
            }
        }
        
        self.eventSource = EventSource()
        let dataTask = await self.eventSource?.dataTask(for: urlRequest)
        
        if let dataTask {
            for await event in await dataTask.events() {
                switch event {
                case .open:
                    print("Connection was opened.")
                case .error(let error):
                    computeSpinner(pointUrl: urlRequest.url, router: router, computeType: .delete)
                    throw error
                case .event(let event):
                    // Stop spinner
                    computeSpinner(pointUrl: urlRequest.url, router: router, computeType: .delete)
                    return (event, false)
                case .closed:
                    computeSpinner(pointUrl: urlRequest.url, router: router, computeType: .delete)
                    print("Connection was closed.")
                    return (nil, true)
                }
            }
        }
        
        return (nil, false)
    }
}

// MARK: Mock Request

extension URLRequestClient {
    private func performMockAPIFromJSON(_ path: String) async throws -> Data {
        if let fileUrl = Bundle.main.url(forResource: path, withExtension: "json") {
            do {
                let data = try Data(contentsOf: fileUrl, options: [])
                return (data as Data)
            } catch (let error) {
                print(error.localizedDescription)
                throw error
            }
        } else {
            throw ErrorHandler.generic(message: "No json file found!")
        }
    }
}

// MARK: Logger

extension URLRequestClient {
    private func log(for request: APIConfiguration?, response: HTTPURLResponse?, responseTime: TimeInterval?, data: Data?, error: Error?) {
        // Optimization: Don't construct log string if we are not going to print/log it
        // However, this log function is only called if router.needsToPrintLogs is true or if error occurs
        
        let urlString = response?.url?.absoluteString ?? ""
        let statusCode = response?.statusCode
        let responseHeader = (response?.allHeaderFields as? [String:Any]) ?? [:]
        let rawResponse = data?.rawResponse ?? response?.description
        let formattedResponseTime = evaluateResponseTime(responseTime: responseTime)
        
        var info = ""
        info.append("URL: \(urlString)\n")
        if responseTime != nil {
            info.append("RESPONSE TIME: \(formattedResponseTime)\n")
        }
        info.append("STATUS CODE: \(statusCode ?? 200))\n\n")
        info.append("RESPONSE FROM SERVER:\n")
        info.append("Response HTTP Headers ⬇️\n\(responseHeader.logInfo())\n")
        info.append("Response Body ⬇️\n\(rawResponse ?? "Missing raw response")")
        
        Log.info(info)
        
        guard let httpResponse = response else { return }
        if !httpResponse.isResponseOK() || data == nil || error != nil {
            if let error = error {
                Log.error("Network failed (status code: \(statusCode ?? 500)) for: \(response?.url?.path ?? "") with error:\n\(error)")
            }
            else {
                Log.error("Network failed (status code: \(statusCode ?? 500)) for: \(response?.url?.path ?? "")")
            }
        }
    }
    
    private func evaluateResponseTime(responseTime: TimeInterval?) -> String {
        guard let responseTimeSafe = responseTime else { return "⚠️ Unable to evaluate response time" }
        switch responseTimeSafe {
        case 0...5.0:
            return String(format: "%.2fs ✅", responseTimeSafe)
        case 5.1...10.0:
            return String(format: "%.2fs ⚠️", responseTimeSafe)
        default:
            return String(format: "%.2fs ❌", responseTimeSafe)
        }
    }
}

// MARK: Client Configurator

public struct RequestClientConfigurator {
    public init(urlSession: URLSession = .shared,
                needsLoader: Bool = true,
                needsRetry: Bool = true,
                retryLimit: Int = 3,
                timeoutInterval: TimeInterval = 30.0,
                cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) {
        self.urlSession = urlSession
        self.needsLoader = needsLoader
        self.needsRetry = needsRetry
        self.retryLimit = retryLimit
        self.timeoutInterval = timeoutInterval
        self.cachePolicy = cachePolicy
    }
    
    var urlSession: URLSession
    var needsLoader: Bool
    var needsRetry: Bool
    var retryLimit: Int
    var timeoutInterval: TimeInterval
    var cachePolicy: URLRequest.CachePolicy
}

// MARK: Utils

extension URLRequestClient {
    func formDataBody(params: [String : Any]) -> String {
        var data = [String]()
        for(key, value) in params {
            data.append(key + "=\(value)")
        }
        return data.map { String($0) }.joined(separator: "&")
    }
    
    enum ComputeDispatcherType {
        case createOrEdit
        case delete
    }
}

extension URLResponse {
    func getStatusCode() -> Int? {
        if let httpResponse = self as? HTTPURLResponse {
            return httpResponse.statusCode
        }
        return nil
    }
}
