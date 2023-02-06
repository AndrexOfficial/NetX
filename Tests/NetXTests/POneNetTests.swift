import XCTest
import Cache
@testable import NetX

final class NetXTests: XCTestCase {
    
    var networkManager: URLRequestProtocol!
    
    override func setUp() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        
        let netManager = URLRequestClient(requestClientConfigurator: RequestClientConfigurator(urlSession: session, needsLoader: true, needsRetry: true, retryLimit: 3, timeoutInterval: 30.0, cachePolicy: .reloadRevalidatingCacheData))
        networkManager = netManager
    }
    
    override func tearDown() {
        networkManager = nil
    }
    
    func test_MockedPostmanResponse_Unauthorized() async throws {
        do {
            let mockedRequestResponse: Data = try await FitmentClient().mockedServer(path: "unauthorized")
            print(String(data: mockedRequestResponse, encoding: .utf8) ?? "")
            // should arrive nil
            XCTAssertNil(mockedRequestResponse, "Expected nil but arrived filled")
        } catch (let mockedResponseError) {
            let convertedServerError = mockedResponseError as! ErrorHandler
            XCTAssertNotNil(mockedResponseError, "Error should be not nil instead found it nil")
            XCTAssertNotNil(convertedServerError, "Error should be not nil instead found it nil")
            XCTAssertTrue(convertedServerError.errorDescription == "Unauthorized")
        }
    }
    
    func test_MockedPostmanResponse_ServerError() async throws {
        do {
            let mockedRequestResponse: Data = try await FitmentClient().mockedServer(path: "serverError")
            print(String(data: mockedRequestResponse, encoding: .utf8) ?? "")
            // should arrive nil
            XCTAssertNil(mockedRequestResponse, "Expected nil but arrived filled")
        } catch (let mockedResponseError) {
            let convertedServerError = mockedResponseError as! ErrorHandler
            XCTAssertNotNil(mockedResponseError, "Error should be not nil instead found it nil")
            XCTAssertNotNil(convertedServerError, "Error should be not nil instead found it nil")
            XCTAssertTrue(convertedServerError.errorDescription == "Internal server error")
        }
    }
    
    func test_MockedResponse() async throws {
        let mockedFront = Front(ipCodes: nil, runFlat: true, marking: "PZERO", flagXl: false, frontDimWidth: 235, frontDimLoadIndex: 88, frontDimRatio: 35, frontDimSpeedIndex: "W", frontDimDiameter: 19)
        let mockedFitmentResult = FitmentModel(rear: nil, front: mockedFront, brandID: "Test_Pirelli")
        
        MockURLProtocol.requestInterceptor = MockFitmentRouter.getFitment(car: "UNIT_TESTS_CAR")
        MockURLProtocol.requestHandler = { sentRequest in
            guard let url = sentRequest.url else {
                throw NSError(domain: "No valid url", code: 1)
            }
            
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, JSONModelCreator.createJSON(mockedFitmentResult)!)
        }
        
        do {
            let mockedRequestResponse = try await FitmentClient(networkManager: networkManager).getFitment(car: "IT_0019_ALFAROMEO_MITO")
            XCTAssertNotNil(mockedRequestResponse.front, "Expected 'front' not nil but arrived nil")
        } catch (let mockedResponseError) {
            XCTAssertNil(mockedResponseError, "Error should be nil instead found filled")
        }
    }
    
    func test_ExpiredToken() async throws {
        let mockedFitmentResult = FitmentModel(rear: nil, front: nil, brandID: "Test_Pirelli")
        
        MockURLProtocol.requestInterceptor = MockFitmentRouter.getFitment(car: "UNIT_TESTS_CAR")
        MockURLProtocol.requestHandler = { sentRequest in
            guard let url = sentRequest.url else {
                throw NSError(domain: "No valid url", code: 1)
            }
            
            let response = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, JSONModelCreator.createJSON(mockedFitmentResult)!)
        }
        
        do {
            let tokenResponse = try await FitmentClient(networkManager: networkManager).getFitment(car: "IT_0019_ALFAROMEO_MITO")
            XCTAssertNotNil(tokenResponse.front, "Expected 'front' not nil but arrived nil")
        } catch (let expiredTokenError) {
            // should return an auth error
            XCTAssertNotNil(expiredTokenError, "Error should be filled instead found nil")
        }
    }
    
    func test_ServerError() async throws {
        let errorResult = ServiceErrorResponse(error: true, reason: "Internal server error", sfccErrors: nil)
        
        MockURLProtocol.requestInterceptor = MockFitmentRouter.getFitment(car: "UNIT_TESTS_CAR")
        MockURLProtocol.requestHandler = { sentRequest in
            guard let url = sentRequest.url else {
                throw NSError(domain: "No valid url", code: 1)
            }
            
            let response = HTTPURLResponse(url: url, statusCode: 509, httpVersion: nil, headerFields: nil)!
            return (response, JSONModelCreator.createJSON(errorResult)!)
        }
        
        do {
            let serverErrorResponse = try await FitmentClient(networkManager: networkManager).getFitment(car: "IT_0019_ALFAROMEO_MITO")
            XCTAssertNil(serverErrorResponse.front, "Expected 'front' nil but arrived filled")
        } catch (let serverError) {
            // Should return an "Internal server error"
            let convertedServerError = serverError as! ErrorHandler
            XCTAssertNotNil(serverError, "Error should be not nil instead found it nil")
            XCTAssertNotNil(convertedServerError, "Error should be not nil instead found it nil")
            XCTAssertTrue(convertedServerError.errorDescription == "Internal server error")
        }
    }
    
    func test_InvalidToken() async throws {
        let errorResult = ServiceErrorResponse(error: true, reason: "Unauthorized", sfccErrors: nil)
        
        MockURLProtocol.requestInterceptor = MockFitmentRouter.mockedServer(path: "unauthorized")
        MockURLProtocol.requestHandler = { sentRequest in
            guard let url = sentRequest.url else {
                throw NSError(domain: "No valid url", code: 1)
            }
            
            let response = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, JSONModelCreator.createJSON(errorResult)!)
        }
        
        do {
            let serverErrorResponse = try await FitmentClient(networkManager: networkManager).getFitment(car: "IT_0019_ALFAROMEO_MITO")
            XCTAssertNil(serverErrorResponse.front, "Expected 'front' nil but arrived filled")
        } catch (let serverError) {
            // Should return an "Unauthorized"
            let convertedServerError = serverError as! ErrorHandler
            XCTAssertNotNil(serverError, "Error should be not nil instead found it nil")
            XCTAssertNotNil(convertedServerError, "Error should be not nil instead found it nil")
            XCTAssertTrue(convertedServerError.errorDescription == "Unauthorized")
        }
    }
    
    // IT_0019_ALFAROMEO_MITO
    func test_ResponseSuccess_Remote() async throws {
        do {
            let fitmentResponse = try await FitmentClient().getFitment(car: "IT_0019_ALFAROMEO_MITO")
            XCTAssertNotNil(fitmentResponse.front, "Expected front tyres instead found empty")
            XCTAssertNotNil(fitmentResponse.rear, "Expected rear tyres instead found empty")
            XCTAssertNotNil(fitmentResponse.brandID, "Expected brandId instead found empty")
        } catch (let getFitmentError) {
            XCTAssertNil(getFitmentError, "Error should be nil instead found filled")
        }
    }
    
    func test_ResponseError_Remote() async throws {
        do {
            let fitmentEmptyResponse = try await FitmentClient().getFitment(car: "")
            XCTAssertNil(fitmentEmptyResponse, "Response should be nil instead found filled")
            XCTFail("Request empty - must fail")
        } catch (let emptyRequestError) {
            XCTAssertNotNil(emptyRequestError, "Error should be filled and valid")
        }
    }

    func testPerformanceExample() throws {
        // This is an example of a performance test case.
        measure {
            // Put the code you want to measure the time of here.
        }
    }
}

extension APIConfiguration {
    var baseURL: String {
        PirelliBaseURL.techChallenge.description
    }
    
    var commonHeaders: [String: String]? {
        PirelliCommonHeaders.defaultConfig.headers
    }
    
    var urlMethod: HttpMethod {
        .get
    }
    
    func refreshToken(oldToken: String?) async throws -> Bool {
        let mockedRefreshTokenResponse: RefreshTokenResponse = try await FitmentClient().mockedServer(path: "refreshToken")
        return mockedRefreshTokenResponse.success ?? false
    }
    
    func setCachedObject<T: Codable>(modelToCache: T, cacheId: String?) {
        // Cache any successfull request to disk.
        do {
            let diskConfig = DiskConfig(name: Bundle.main.bundleIdentifier!)
            let dataCache = try Storage<String, T>(
                    diskConfig: diskConfig,
                    memoryConfig: MemoryConfig(),
                    transformer: TransformerFactory.forCodable(ofType: T.self)
            )
            //
            // MAKE SURE THAT THE CLASS TO CACHE RESPONDS TO:
            // 1. CustomStringConvertible and the
            // 2. var description: String {} is implemented.
            //
            // T.self works in these conditions.
            //
            print("INSIDE DO FUNC")

            try dataCache.setObject(modelToCache, forKey: "\(T.self)\(cacheId ?? "")")
        } catch (let cacheError) {
            print(cacheError)
        }
    }
}

// MARK: - RefreshTokenResponse
struct RefreshTokenResponse: Codable {
    let newToken: String?
    let success: Bool?
}

enum PirelliCommonHeaders {
    case defaultConfig
    
    var headers: [String : String]? {
        switch self {
        case .defaultConfig:
            let commonHeaders: [String : String] = [HTTPHeaderField.connection.rawValue: ConnectionType.keepAlive.rawValue, HTTPHeaderField.contentType.rawValue: ContentType.json.rawValue]
            return commonHeaders
        }
    }
}

enum PirelliBaseURL {
    case techChallenge
    case mockPostmanServer
    case custom(url: String)

    var description: String {
        switch self {
        case .techChallenge:
            return "https://pirelli-tech-challenge.herokuapp.com/"
        case .mockPostmanServer:
            return "https://6870290f-285e-4d7a-a3b6-795a23520e17.mock.pstmn.io/"
        case .custom(let url):
            return url
        }
    }
}
