import Foundation
import Testing
@testable import NetX

@Suite("Error mapping", .tags(.errors))
struct ErrorTests {

    @Test func serviceEnvelopeMessageIsExtracted() {
        let body = Data("{\"error\": true, \"reason\": \"Internal server error\"}".utf8)
        let error = NetXError(statusCode: 509, headers: [:], data: body, error: nil)
        #expect(error.errorDescription == "Internal server error")
        #expect(error.statusCode == 509)
        #expect(error.errorTitle == "Error")
    }

    @Test func oauthStyleEnvelopeIsExtracted() {
        let body = Data("{\"error\": \"invalid_grant\", \"error_description\": \"Bad credentials\", \"status\": \"400\"}".utf8)
        let error = NetXError(statusCode: 400, headers: [:], data: body, error: nil)
        guard case .networkFailed(reason: .serviceError(let title, let message, let status, _)) = error else {
            Issue.record("Expected serviceError, got \(error)")
            return
        }
        #expect(title == "invalid_grant")
        #expect(message == "Bad credentials")
        #expect(status == 400)
    }

    @Test func unknownPayloadFallsBackToStatusCode() {
        let body = Data("{\"front\": null}".utf8)
        let error = NetXError(statusCode: 503, headers: [:], data: body, error: nil)
        guard case .networkFailed(reason: .unacceptableStatusCode(let code, let data)) = error else {
            Issue.record("Expected unacceptableStatusCode, got \(error)")
            return
        }
        #expect(code == 503)
        #expect(data == body)
        #expect(error.responseData == body)
        #expect(error.isRetryable)
        #expect(error.errorDescription == "Something went wrong. Please try again.")
    }

    @Test func rateLimitedCarriesRetryAfter() {
        let error = NetXError(statusCode: 429, headers: ["Retry-After": "7"], data: nil, error: nil)
        guard case .networkFailed(reason: .rateLimited(let retryAfter, let code)) = error else {
            Issue.record("Expected rateLimited, got \(error)")
            return
        }
        #expect(retryAfter == 7)
        #expect(code == 429)
        #expect(error.errorDescription == "Too many requests. Please wait a moment and try again.")
    }

    enum Expectation: Sendable { case offline, timeout, cancelled, transport }

    @Test("URLError codes map to NetX reasons", arguments: [
        (URLError.Code.notConnectedToInternet, Expectation.offline),
        (.dataNotAllowed, .offline),
        (.timedOut, .timeout),
        (.cancelled, .cancelled),
        (.cannotFindHost, .transport),
        (.badServerResponse, .transport)
    ])
    func mapsURLErrors(_ testCase: (code: URLError.Code, expectation: Expectation)) {
        let error = NetXError.map(URLError(testCase.code))
        switch testCase.expectation {
        case .offline:
            #expect(error.isConnectionAbsent)
            #expect(error.errorCodeInt == NSURLErrorNotConnectedToInternet)
        case .timeout:
            #expect(error.isTimeout)
            #expect(error.isRetryable)
        case .cancelled:
            #expect(error.isCancelled)
        case .transport:
            guard case .networkFailed(reason: .networkError(let inner)) = error else {
                Issue.record("Expected networkError, got \(error)")
                return
            }
            #expect((inner as? URLError)?.code == testCase.code)
        }
    }

    @Test func swiftCancellationMapsToCancelled() {
        #expect(NetXError.map(CancellationError()).isCancelled)
    }

    @Test func decodingErrorMapsToParsingFailure() {
        let decodingError = DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "bad"))
        let error = NetXError.map(decodingError)
        guard case .networkFailed(reason: .jsonParsingError) = error else {
            Issue.record("Expected jsonParsingError, got \(error)")
            return
        }
        #expect(error.underlyingError is DecodingError)
    }

    @Test func netXErrorsPassThroughUnchanged() {
        let original = NetXError.networkFailed(reason: .expiredToken)
        #expect(NetXError.map(original).isUnauthorized)
        #expect(NetXError.map(original).statusCode == 401)
    }

    @Test func nsErrorsInURLDomainAreRecognized() {
        let nsError = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        #expect(NetXError.map(nsError).isTimeout)
        let other = NSError(domain: "com.example", code: 12)
        guard case .networkFailed(reason: .genericFailed(_, let code)) = NetXError.map(other) else {
            Issue.record("Expected genericFailed")
            return
        }
        #expect(code == 12)
    }

    @Test func legacyTypealiasStillWorks() {
        let error: ErrorHandler = .generic(message: "legacy")
        #expect(error.isGenericError)
        #expect(error.errorDescription == "legacy")
        #expect(error.errorTitle == "Error")
    }

    @Test func nsErrorBridging() {
        let error = NetXError.networkFailed(reason: .unacceptableStatusCode(statusCode: 503, data: nil))
        let bridged = error as NSError
        #expect(bridged.domain == "com.netx.error")
        #expect(bridged.code == 503)
        #expect(bridged.localizedDescription == "Something went wrong. Please try again.")
        #expect(NetXError.errorDomain == "com.netx.error")
    }

    @Test func descriptionsAreReadable() {
        let error = NetXError.networkFailed(reason: .timeout)
        #expect(error.description.contains("timeout"))
        #expect(error.errorDescription == "The request timed out. Please try again.")
        #expect(NetXError.networkFailed(reason: .connectionAbsent).errorDescription == "No internet connection. Check your network and try again.")
        #expect(NetXError.networkFailed(reason: .cancelled).errorDescription == "The request was cancelled.")
    }

    @Test func serverErrorBodyIsSurfacedEndToEnd() async {
        let server = MockServer()
        let client = TestSupport.makeClient { $0.needsRetry = false }
        server.stub("GET", "/tyres", .json(["error": true, "reason": "Internal server error"] as [String: AnyCodable], status: 509))
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "tyres"))
        }
        #expect(error?.errorDescription == "Internal server error")
        #expect(error?.statusCode == 509)
    }

    @Test func customSuccessCodesAreRespected() async throws {
        let server = MockServer()
        let client = TestSupport.makeClient()
        server.stub("GET", "/teapot", .json(Item(id: 418, name: "teapot"), status: 418))
        let strict = TestRouter(server: server, path: "teapot")
        await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(strict)
        }
        let lenient = strict.with { $0.successStatusCodes = [200, 418] }
        let item: Item = try await client.performURLRequest(lenient)
        #expect(item.id == 418)
    }
}
