import Foundation
import Testing
@testable import NetX

@Suite("Retry policy", .tags(.retry))
struct RetryTests {
    let server = MockServer()
    let sleeper = RecordingSleeper()
    let client: URLRequestClient

    init() {
        client = TestSupport.makeClient(sleeper: sleeper)
    }

    @Test("Retryable status codes are retried until success", arguments: [500, 502, 503, 504, 429, 408])
    func retriesUntilSuccess(code: Int) async throws {
        server.stubSequence("GET", "/flaky", [.status(code), .status(code), .json(Item(id: 1, name: "ok"))])
        let item: Item = try await client.performURLRequest(TestRouter(server: server, path: "flaky"))
        #expect(item.id == 1)
        #expect(server.requestCount(path: "flaky") == 3)
        #expect(sleeper.delays.count == 2)
    }

    @Test func givesUpAfterMaxRetries() async {
        server.stub("GET", "/down", .status(503))
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "down"))
        }
        #expect(server.requestCount(path: "down") == 4)
        #expect(error?.statusCode == 503)
        #expect(error?.isRetryable == true)
        #expect(sleeper.delays == [0.01, 0.02, 0.04])
    }

    @Test("Client errors are never retried", arguments: [400, 401, 403, 404, 422])
    func clientErrorsAreNotRetried(code: Int) async {
        server.stub("GET", "/nope", .status(code))
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "nope"))
        }
        #expect(server.requestCount(path: "nope") == 1)
        #expect(error?.statusCode == code)
        #expect(sleeper.delays.isEmpty)
    }

    @Test func postIsNotRetriedByDefault() async {
        server.stub("POST", "/orders", .status(503))
        await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "orders", method: .post))
        }
        #expect(server.requestCount(path: "orders") == 1)
    }

    @Test func postIsRetriedWhenThePolicyAllowsIt() async throws {
        server.stubSequence("POST", "/orders", [.status(503), .status(503), .json(Item(id: 2, name: "created"))])
        let router = TestRouter(server: server, path: "orders", method: .post).with {
            $0.retryPolicy = RetryPolicy(maxRetries: 2, baseDelay: 0, jitter: 0, retriesNonIdempotentMethods: true)
        }
        let item: Item = try await client.performURLRequest(router)
        #expect(item.id == 2)
        #expect(server.requestCount(path: "orders") == 3)
    }

    @Test func retryAfterHeaderIsHonored() async throws {
        server.stubSequence("GET", "/limited", [.status(429, headers: ["Retry-After": "2"]), .json(Item(id: 3, name: "ok"))])
        let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "limited"))
        #expect(sleeper.delays == [2.0])
    }

    @Test func retryAfterIsCapped() async throws {
        server.stubSequence("GET", "/limited", [.status(503, headers: ["Retry-After": "3600"]), .json(Item(id: 3, name: "ok"))])
        let router = TestRouter(server: server, path: "limited").with {
            $0.retryPolicy = RetryPolicy(maxRetries: 1, baseDelay: 0, jitter: 0, maxRetryAfter: 5)
        }
        let _: Item = try await client.performURLRequest(router)
        #expect(sleeper.delays == [5.0])
    }

    @Test func retryAfterHTTPDateIsParsed() {
        let now = Date(timeIntervalSince1970: 1_445_412_450) // Wed, 21 Oct 2015 07:27:30 GMT
        let delay = RetryPolicy.parseRetryAfter("Wed, 21 Oct 2015 07:28:00 GMT", now: now)
        #expect(delay == 30)
        #expect(RetryPolicy.parseRetryAfter("12") == 12)
        #expect(RetryPolicy.parseRetryAfter("garbage") == nil)
        #expect(RetryPolicy.parseRetryAfter(nil) == nil)
    }

    @Test("Exponential back-off is capped", arguments: [0, 1, 2, 3, 4, 10])
    func exponentialBackoff(attempt: Int) {
        let policy = RetryPolicy(maxRetries: 10, baseDelay: 0.5, maxDelay: 15, multiplier: 2, jitter: 0)
        let expected = min(0.5 * pow(2, Double(attempt)), 15)
        #expect(policy.delay(forAttempt: attempt) == expected)
    }

    @Test func jitterStaysWithinBounds() {
        let policy = RetryPolicy(maxRetries: 3, baseDelay: 1, maxDelay: 10, multiplier: 2, jitter: 0.25)
        let lowest = policy.delay(forAttempt: 1) { range in range.lowerBound }
        let highest = policy.delay(forAttempt: 1) { range in range.upperBound }
        #expect(lowest == 1.5)
        #expect(highest == 2.5)
        let random = policy.delay(forAttempt: 1)
        #expect((1.5...2.5).contains(random))
        if #available(iOS 16, *) {
            #expect(policy.delayDuration(forAttempt: 0, retryAfter: 3) == .seconds(3))
        }
    }

    @Test("Transport failures are retried", arguments: [URLError.Code.timedOut, .networkConnectionLost, .cannotConnectToHost])
    func transportErrorsAreRetried(code: URLError.Code) async throws {
        server.stubSequence("GET", "/flaky", [.failure(code), .json(Item(id: 5, name: "ok"))])
        let item: Item = try await client.performURLRequest(TestRouter(server: server, path: "flaky"))
        #expect(item.id == 5)
        #expect(server.requestCount(path: "flaky") == 2)
    }

    @Test func nonRetryableTransportErrorFailsImmediately() async {
        server.stub("GET", "/tls", .failure(.serverCertificateUntrusted))
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "tls"))
        }
        #expect(server.requestCount(path: "tls") == 1)
        #expect((error?.underlyingError as? URLError)?.code == .serverCertificateUntrusted)
    }

    @Test func needsRetryFalseDisablesRetries() async {
        let noRetry = TestSupport.makeClient(sleeper: sleeper) { $0.needsRetry = false }
        server.stub("GET", "/down", .status(503))
        await #expect(throws: NetXError.self) {
            let _: Item = try await noRetry.performURLRequest(TestRouter(server: server, path: "down"))
        }
        #expect(server.requestCount(path: "down") == 1)
    }

    @Test func legacyRetryLimitMirrorsThePolicy() {
        var configuration = RequestClientConfigurator(retryLimit: 7)
        #expect(configuration.retryPolicy.maxRetries == 7)
        configuration.retryLimit = 2
        #expect(configuration.retryPolicy.maxRetries == 2)
        #expect(configuration.retryLimit == 2)
    }

    @Test func cancellationStopsRetrying() async throws {
        let slowSleeper = RecordingSleeper(actuallySleeps: true)
        let slowClient = TestSupport.makeClient(sleeper: slowSleeper) {
            $0.retryPolicy = RetryPolicy(maxRetries: 5, baseDelay: 0.3, jitter: 0)
        }
        server.stub("GET", "/down", .status(503))
        let task = Task {
            let _: Item = try await slowClient.performURLRequest(TestRouter(server: server, path: "down"))
        }
        try await TestSupport.sleep(0.05)
        task.cancel()
        let error = await #expect(throws: NetXError.self) { try await task.value }
        #expect(error?.isCancelled == true)
        #expect(server.requestCount(path: "down") <= 2)
    }

    @Test func errorsClassifyRetryability() {
        #expect(NetXError.networkFailed(reason: .timeout).isRetryable)
        #expect(NetXError.networkFailed(reason: .unacceptableStatusCode(statusCode: 503, data: nil)).isRetryable)
        #expect(NetXError.networkFailed(reason: .rateLimited(retryAfter: nil, statusCode: 429)).isRetryable)
        #expect(!NetXError.networkFailed(reason: .unacceptableStatusCode(statusCode: 404, data: nil)).isRetryable)
        #expect(!NetXError.networkFailed(reason: .cancelled).isRetryable)
        #expect(!NetXError.generic(message: "x").isRetryable)
    }
}
