//
//  URLRequestClient.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 21/09/22.
//

import Foundation
import EventSource

public protocol URLRequestProtocol {
    func performURLRequest<T: Codable>(_ router: APIConfiguration, cacheId: String?, imageData: Data?) async throws -> T
    func performMockURLRequest<T: Codable>(jsonFileName: String) async throws -> T
    func connectToSSE(router: APIConfiguration) async throws -> (ServerMessage?, Bool)
}

public class URLRequestClient: URLRequestProtocol {
    
    public static let shared = URLRequestClient(requestClientConfigurator: RequestClientConfigurator(urlSession: .shared,
                                                                                                     needsLoader: true,
                                                                                                     needsRetry: true,
                                                                                                     retryLimit: 3,
                                                                                                     timeoutInterval: 30.0,
                                                                                                     cachePolicy: .useProtocolCachePolicy))
    
    private var requestClientConfigurator = RequestClientConfigurator()
    
    /// Reachability + Init
    public init(requestClientConfigurator: RequestClientConfigurator) {
        self.requestClientConfigurator = requestClientConfigurator
        self.urlSession = requestClientConfigurator.urlSession
        
        do {
            reachability = try Reachability()
            try reachability?.startNotifier()
            
            reachability?.whenReachable = { _ in
                self.isNetworkReachable = true
            }
            
            reachability?.whenUnreachable = { _ in
                self.isNetworkReachable = false
            }
        } catch {}
    }
    
    private var reachability: Reachability?
    private(set) var isNetworkReachable: Bool = true
    
    private let queue = DispatchQueue(label: "com.netx.queue")
    
    // Retry
    private var retryDispatcher: [(retryCounter: Int, url: URL?)] = []
    
    // Spinner
    private var spinnerRequestsDispatcher: [URL?] = []
    
    private var urlSession: URLSession = .shared
    private var eventSource: EventSource?
    
    public func performURLRequest<T: Codable>(_ router: APIConfiguration, cacheId: String? = nil, imageData: Data? = nil) async throws -> T {
        var tmpURLRequest: URLRequest!
        do {
            let computedURLRequest = try await createURLRequest(router: router, isImageUpload: imageData != nil, imageData: imageData)
            tmpURLRequest = computedURLRequest
        } catch (let urlRequestFailure) {
            throw urlRequestFailure
        }
        do {
            let requestPerformerResults: T = try await urlRequestPerformer(
                urlRequest: tmpURLRequest,
                router: router,
                isImageUpload: imageData != nil
            )
            return requestPerformerResults
        } catch (let requestPerformerError) {
            throw requestPerformerError
        }
    }
    
    private func urlRequestPerformer<T: Codable>(urlRequest: URLRequest, router: APIConfiguration, isImageUpload: Bool) async throws -> T {
        do {
            let requestSuccess: T = try await performURLRequestInternal(request: urlRequest, router: router, isImageUpload: isImageUpload)
            return requestSuccess
        } catch (let requestError) {
            computeSpinner(pointUrl: urlRequest.url, router: router, computeType: .delete)
            throw requestError
        }
    }
    
    public func performMockURLRequest<T: Codable>(jsonFileName: String) async throws -> T {
        do {
            let mockedRequestSuccess: T = try await performMockURLRequestInternal(fileName: jsonFileName)
            return mockedRequestSuccess
        } catch (let mockedRequestError) {
            throw mockedRequestError
        }
    }
    
    // MARK: - Perform remote API call
    
    private func performURLRequestInternal<T: Codable>(request: URLRequest, router: APIConfiguration, cacheId: String? = nil, isImageUpload: Bool) async throws -> T {
        do {
            // Start request response timer
            let startTime = DispatchTime.now().uptimeNanoseconds
            
            // perform asyc/await URLRequest
            let (data, response) = try await urlSession.data(for: request)
            
            let elapsedNanoseconds = DispatchTime.now().uptimeNanoseconds - startTime
            
            if router.needsToPrintLogs {
                log(for: router, response: (response as? HTTPURLResponse), responseTime: (TimeInterval(elapsedNanoseconds)/1e9), data: data, error: nil)
            }
            
            guard let httpResponse = response as? HTTPURLResponse else {
                throw ErrorHandler.networkFailed(reason: .genericNetworkFailure)
            }
            
            if httpResponse.isResponseInSequence(sequence: router.successStatusCodes) {
                do {
                    let decodedResponse: T = try await urlRequestSuccessSanitizer(request: request, httpResponse: httpResponse, responseTime: (TimeInterval(elapsedNanoseconds)/1e9), data: data, router: router)
                    return decodedResponse
                } catch (let sanitizerError) {
                    throw sanitizerError
                }
            } else {
                // we call the retry because of an error
                if httpResponse.statusCode == 401 {
                    if checkTokenIsValid(router: router) {
                        guard requestClientConfigurator.needsRetry else {
                            throw ErrorHandler(urlResponse: response, data: data, error: ErrorHandler.networkFailed(reason: .genericNetworkFailure))
                        }
                        let retryResults: T = try await retryLoopDispatcher(request: request, router: router)
                        return retryResults
                    } else {
                        do {
                            let refreshTokenIsValid = try await performRefreshToken(router: router)
                            if refreshTokenIsValid {
                                guard requestClientConfigurator.needsRetry else {
                                    throw ErrorHandler(urlResponse: response, data: data, error: ErrorHandler.networkFailed(reason: .genericNetworkFailure))
                                }
                                var requestNewHeaders = request
                                requestNewHeaders.setHeaders(from: router, isImageUpload: isImageUpload)
                                let retryResults: T = try await retryLoopDispatcher(request: requestNewHeaders, router: router)
                                return retryResults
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
                    let retryResult: T = try await retryLoopDispatcher(request: request, router: router)
                    return retryResult
                }
                
                // fallback
                throw ErrorHandler(urlResponse: response, data: data, error: ErrorHandler.networkFailed(reason: .genericNetworkFailure))
            }
        } catch (let urlRequestErrorCatched) {
            throw urlRequestErrorCatched
        }
    }
    
    // MARK: - Perform mock API call
    
    private func performMockURLRequestInternal<T: Codable>(fileName: String) async throws -> T {
        do {
            let startTime = DispatchTime.now().uptimeNanoseconds
            let mockedDataResponse = try await performMockAPIFromJSON(fileName)
            let elapsedNanoseconds = DispatchTime.now().uptimeNanoseconds - startTime
            
            do {
                let decodedObject = try JSONDecoder().decode(T.self, from: mockedDataResponse)
                log(for: nil, response: nil, responseTime: (TimeInterval(elapsedNanoseconds)/1e9), data: mockedDataResponse, error: nil)
                return decodedObject
            }
            catch (let decodingError) {
                log(for: nil, response: nil, responseTime: (TimeInterval(elapsedNanoseconds)/1e9), data: mockedDataResponse, error: decodingError)
                throw ErrorHandler.networkFailed(reason: .genericNetworkFailure)
            }
        } catch (let mockApiError) {
            throw mockApiError
        }
    }
    
    private func urlRequestSuccessSanitizer<T: Codable>(request: URLRequest, httpResponse: HTTPURLResponse, responseTime: TimeInterval?, data: Data, router: APIConfiguration, cacheId: String? = nil) async throws -> T {
        do {
            var tmpData = data
            if data.isEmpty, let emptyJson = "{}".data(using: .utf8) {
                tmpData = emptyJson
            }
            let jsonDecoder = JSONDecoder()
            jsonDecoder.dateDecodingStrategy = .formatted(.iso8601Full)
            let decodedObject = try jsonDecoder.decode(T.self, from: tmpData)
            
            // Cache any successfull request to disk.
            router.setCachedObject(modelToCache: decodedObject, cacheId: cacheId)
            // Compute Spinner
            computeSpinner(pointUrl: request.url, router: router, computeType: .delete)
            
            let accessToken = httpResponse.allHeaderFields[HTTPHeaderField.authentication.rawValue] as? String
            router.setAuthToken(token: accessToken)
            
            return decodedObject
        } catch (let decodingError) {
            if router.needsToPrintLogs {
                print("• Storage • -> something wrong: \(decodingError)")
                log(for: router, response: httpResponse, responseTime: responseTime, data: data, error: decodingError)
            }
            throw ErrorHandler.networkFailed(reason: .jsonParsingError(decodingError))
        }
    }
}

// MARK: Refresh Token

extension URLRequestClient {
    private func performRefreshToken(router: APIConfiguration) async throws -> Bool {
        do {
            guard let oldTokenSafe = router.authToken else {
                throw ErrorHandler.networkFailed(reason: .missingOldToken)
            }
            return try await router.refreshToken(oldToken: oldTokenSafe)
        } catch (let refreshTokenError) {
            throw refreshTokenError
        }
    }
    
    // Perform refresh token call and then we will retry
    // ?? Potrebbe entrare x volte a fare la refreshToken
    // Possiamo fare check del JWT usando Date().now e il expDate del JWT
    // let jwt = JWTManager.default.decode(jwtToken: jwtToken)
    // dateNow > expDate --> JWT Expired else JWT Valid
    // Se scaduto faccio la refreshToken con try await e aspetto il result, poi continuo con la retry della urlRequest
    private func checkTokenIsValid(router: APIConfiguration) -> Bool {
        return router.isTokenValid(token: router.authToken)
    }
}

// MARK: Retry

extension URLRequestClient {
    private func retryLoopDispatcher<T: Codable>(request: URLRequest, router: APIConfiguration) async throws -> T {
        // Perform x attempts, and retry on any failure
        do {
            let retryCountForRequest = retryDispatcher.first(where: { $0.url == request.url })?.retryCounter ?? 0
            // for _ in retryCountForRequest..<(requestClientConfigurator.retryLimit - 1) {
            for _ in stride(from: retryCountForRequest, to: requestClientConfigurator.retryLimit, by: 1) {
                do {
                    let retryResults: T = try await retry(urlRequest: request, router: router)
                    return retryResults
                } catch {
                    print(error)
                    continue
                }
            }
            
            // final attempt, will throw an error if it fails
            let retryResults: T = try await retry(urlRequest: request, router: router)
            return retryResults
        } catch (let retryErrorCatched) {
            throw retryErrorCatched
        }
    }
    
    private func retry<T: Codable>(urlRequest: URLRequest, router: APIConfiguration, cacheId: String? = nil) async throws -> T {
        do {
            // modify or append new retry item
            retryDispatcher = computeRetryDispatcher(url: urlRequest.url, computeType: .createOrEdit)
            
            // Start request response timer
            let startTime = DispatchTime.now().uptimeNanoseconds
            
            // perform asyc/await URLRequest
            let (data, response) = try await urlSession.data(for: urlRequest)
            
            let elapsedNanoseconds = DispatchTime.now().uptimeNanoseconds - startTime
            
            if router.needsToPrintLogs {
                log(for: router, response: (response as? HTTPURLResponse), responseTime: (TimeInterval(elapsedNanoseconds)/1e9), data: data, error: nil)
                
                print("HTTP Request Retried: \((response as? HTTPURLResponse)?.statusCode ?? 0)\nRetry count: \(retryDispatcher.first(where: { $0.url == urlRequest.url })?.retryCounter ?? 0)\nRequest: \(urlRequest.url?.description ?? "")")
            }
            if let httpResponse = response as? HTTPURLResponse,
               httpResponse.isResponseInSequence(sequence: router.successStatusCodes) {
                do {
                    let decodedResponse: T = try await urlRequestSuccessSanitizer(request: urlRequest, httpResponse: httpResponse, responseTime: (TimeInterval(elapsedNanoseconds)/1e9), data: data, router: router)
                    retryDispatcher = computeRetryDispatcher(url: urlRequest.url, computeType: .delete)
                    return decodedResponse
                } catch (let sanitizerError) {
                    throw sanitizerError
                }
            } else {
                throw ErrorHandler(urlResponse: response, data: data, error: ErrorHandler.networkFailed(reason: .genericNetworkFailure))
            }
        } catch (let retryError) {
            throw retryError
        }
    }
    
    private func computeRetryDispatcher(url: URL?, computeType: ComputeDispatcherType) -> [(retryCounter: Int, url: URL?)] {
        guard let urlSafe = url else { return [] }
        var tmpRetryDispatcher = retryDispatcher
        
        switch computeType {
        case .createOrEdit:
            if let retryIndex = tmpRetryDispatcher.firstIndex(where: { $0.url == urlSafe }) {
                tmpRetryDispatcher[retryIndex] = ((retryDispatcher[retryIndex].retryCounter) + 1, urlSafe)
            } else {
                tmpRetryDispatcher.append((1, urlSafe))
            }
            
            return tmpRetryDispatcher
        case .delete:
            if let retryIndex = tmpRetryDispatcher.firstIndex(where: { $0.url == urlSafe }) {
                tmpRetryDispatcher.remove(at: retryIndex)
                return tmpRetryDispatcher
            } else {
                return tmpRetryDispatcher
            }
        }
    }
}

// MARK: Spinner

extension URLRequestClient {
    private func computeSpinner(pointUrl: URL?, router: APIConfiguration, computeType: ComputeDispatcherType) {
        queue.async {
            var tmpUrlRequests = self.spinnerRequestsDispatcher
            
            guard let pointUrlSafe = pointUrl else {
                return
            }
            
            switch computeType {
            case .createOrEdit:
                tmpUrlRequests.append(pointUrlSafe)
            case .delete:
                guard tmpUrlRequests.count > 0 else { return }
                let urlIndex = tmpUrlRequests.firstIndex(where: { $0 == pointUrlSafe }) ?? 0
                tmpUrlRequests.remove(at: urlIndex)
            }
            
            if self.requestClientConfigurator.needsLoader, router.loaderLottieConfig != nil {
                if !tmpUrlRequests.isEmpty {
                    Loader.show(loaderLottieConfig: router.loaderLottieConfig)
                } else {
                    Loader.hide()
                }
            }
            
            self.spinnerRequestsDispatcher = tmpUrlRequests
        }
    }
}


// MARK: Create URLRequest

extension URLRequestClient {
    
    
    private func createURLRequest(router: APIConfiguration, isImageUpload: Bool = false, imageData: Data? = nil) async throws -> URLRequest {
        guard let baseURL = URL(string: router.baseURL.description) else {
            throw ErrorHandler.networkFailed(reason: .badUrl)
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
            throw ErrorHandler.networkFailed(reason: .genericNetworkFailure)
        }
        
        var urlRequest = URLRequest(url: url, cachePolicy: requestClientConfigurator.cachePolicy, timeoutInterval: requestClientConfigurator.timeoutInterval)
        urlRequest.httpMethod = router.urlMethod.rawValue
        
        // Start spinner
        computeSpinner(pointUrl: urlRequest.url, router: router, computeType: .createOrEdit)
        
        if !isImageUpload {
            // HTTP Body
            if let body = router.body {
                do {
                    urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
                } catch {
                    throw ErrorHandler.networkFailed(reason: .jsonParsingError(error))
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
        } else {
            // HTTP Body for multipart requests
            let boundary = UUID().uuidString
            let mimeType = imageData?.mimeType ?? "image/jpeg"
            let fileName = "\(boundary).jpeg"
            let fieldName = "file"
            
            if let imageData {
                let multipartFormDict = [fieldName: (imageData, filename: fileName)]
                urlRequest.setMultipartFormDataBody(params: multipartFormDict, boundary: boundary, mimeType: mimeType)
            }
            
            urlRequest.setHeaders(from: router, isImageUpload: isImageUpload, boundary: boundary)
        }
        
        if !isImageUpload {
            urlRequest.setHeaders(from: router, isImageUpload: isImageUpload)
        }
        
        if router.needsToPrintLogs {
            print("URLRequest created for \(router.path ?? ""):\nRequest Method: \(urlRequest.httpMethod ?? "")\nRequest Headers: \(urlRequest.allHTTPHeaderFields?.description ?? "")\nRequest Body: \(String(data: urlRequest.httpBody ?? Data(), encoding: .utf8) ?? "")")
            
        }
        return urlRequest
    }
}

// MARK: SEE (Stream-Event Handling)

extension URLRequestClient {

    // Method to establish SSE connection
    public func connectToSSE(router: APIConfiguration) async throws -> (ServerMessage?, Bool) {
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
        
        urlRequest.setHeaders(from: router, isImageUpload: false)
        
        // HTTP Body
        if let body = router.body {
            do {
                urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
            } catch {
                //
            }
        }
        
        self.eventSource = EventSource()
        let dataTask = self.eventSource?.dataTask(for: urlRequest)
        
        if let dataTask {
            for await event in dataTask.events() {
                switch event {
                case .open:
                    print("Connection was opened.")
                case .error(let error):
                    throw error
                case .message(let message):
                    // Stop spinner
                    computeSpinner(pointUrl: urlRequest.url, router: router, computeType: .delete)
                    return (message, false)
                case .closed:
                    print("Connection was closed.")
                    return (nil, true)
                }
            }
        }

//        let task = URLSession.shared.dataTask(with: urlRequest) { [weak self] data, response, error in
//            guard let self = self, error == nil else {
//                onError(error ?? URLError(.badServerResponse))
//                return
//            }
//
//            if let data = data, let dataString = String(data: data, encoding: .utf8) {
//                self.parseSSEData(router: router, urlRequest: urlRequest, dataString: dataString, onEventReceived: onEventReceived)
//            }
//        }
//        task.resume()
        
        return (nil, false)
    }

    // Method to parse SSE data
    private func parseSSEData<T: Codable>(router: APIConfiguration, urlRequest: URLRequest, dataString: String, onEventReceived: (_ sseData: T?, _ streamClosed: Bool) -> Void) {
        let events = dataString.components(separatedBy: "\n\n")
        for event in events {
            let lines = event.components(separatedBy: "\n")
            for line in lines {
                if !line.contains("data: [DONE]") {
                    if line.hasPrefix("data:") {
                        let dataValue = String(line.dropFirst("data:".count))
                        if let jsonData = dataValue.data(using: .utf8) {
                            do {
                                let decodedObject = try JSONDecoder().decode(T.self, from: jsonData)
                                onEventReceived(decodedObject, false)
                                // Stop spinner
                                computeSpinner(pointUrl: urlRequest.url, router: router, computeType: .delete)
                            } catch {
                                onEventReceived(nil, true)
                                print("Error decoding JSON: \(error)")
                            }
                        }
                    }
                } else {
                    onEventReceived(nil, true)
                    // Stop spinner
                    computeSpinner(pointUrl: urlRequest.url, router: router, computeType: .delete)
                }
            }
        }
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
        
        let urlString = response?.url?.absoluteString ?? ""
        let statusCode = response?.statusCode
        let responseHeader = (response?.allHeaderFields as? [String:Any]) ?? [:]
        let rawResponse = data?.rawResponse ?? response?.description
        let formattedResponseTime = evaluateResponseTime(responseTime: responseTime)
        
        var info = """
        """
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

extension DateFormatter {
    static let iso8601Full: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}
