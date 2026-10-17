import Foundation
import Testing
@testable import NetX

@Suite("Response decoding", .tags(.decoding))
struct DecodingTests {
    let server = MockServer()
    let client = TestSupport.makeClient()

    @Test func decodesJSONModel() async throws {
        server.stub("GET", "/items/1", .json(Item(id: 1, name: "one")))
        let item: Item = try await client.performURLRequest(TestRouter(server: server, path: "items/1"))
        #expect(item == Item(id: 1, name: "one"))
    }

    @Test func rawDataIsReturnedUntouched() async throws {
        let payload = Data([0xFF, 0x00, 0x10, 0x7F])
        server.stub("GET", "/blob", MockResponse(status: 200, headers: ["Content-Type": "application/octet-stream"], body: payload))
        let data: Data = try await client.performURLRequest(TestRouter(server: server, path: "blob"))
        #expect(data == payload)
    }

    @Test func stringBodyIsReturnedAsText() async throws {
        server.stub("GET", "/hello", .text("hello, world"))
        let text: String = try await client.performURLRequest(TestRouter(server: server, path: "hello"))
        #expect(text == "hello, world")
    }

    @Test func emptyResponseType() async throws {
        server.stub("DELETE", "/items/1", .status(204))
        let empty: EmptyResponse = try await client.performURLRequest(TestRouter(server: server, path: "items/1", method: .delete))
        #expect(empty == EmptyResponse())
        try await client.perform(TestRouter(server: server, path: "items/1", method: .delete))
        #expect(server.requestCount() == 2)
    }

    struct Sparse: Codable, Equatable {
        var name: String?
    }

    @Test func emptyBodyDecodesAsEmptyObjectForLegacyCompatibility() async throws {
        server.stub("GET", "/sparse", .status(200))
        let value: Sparse = try await client.performURLRequest(TestRouter(server: server, path: "sparse"))
        #expect(value == Sparse(name: nil))
    }

    @Test func emptyBodyDecodesAsNilForOptionals() async throws {
        server.stub("GET", "/maybe", .status(200))
        let value: Item? = try await client.performURLRequest(TestRouter(server: server, path: "maybe"))
        #expect(value == nil)
    }

    @Test func decodingFailureIsReportedWithUnderlyingError() async throws {
        server.stub("GET", "/broken", .text("definitely not json"))
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "broken"))
        }
        guard case .networkFailed(reason: .jsonParsingError(let underlying))? = error else {
            Issue.record("Expected jsonParsingError, got \(String(describing: error))")
            return
        }
        #expect(underlying is DecodingError)
        #expect(error?.underlyingError is DecodingError)
    }

    struct Dated: Codable {
        var date: Date
    }

    @Test("Flexible date strategy parses common formats", arguments: [
        "\"2024-01-31T10:20:30Z\"",
        "\"2024-01-31T10:20:30.123Z\"",
        "\"2024-01-31T10:20:30+01:00\"",
        "\"2024-01-31T11:20:30.500+01:00\"",
        "\"2024-01-31T10:20:30.123+0100\"",
        "\"2024-01-31\"",
        "1706696430",
        "1706696430000"
    ])
    func parsesDates(raw: String) throws {
        let json = Data("{\"date\": \(raw)}".utf8)
        let decoded = try JSONDecoder.netxDefault().decode(Dated.self, from: json)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = calendar.dateComponents([.year, .month, .day], from: decoded.date)
        #expect(components.year == 2024)
        #expect(components.month == 1)
        #expect(components.day == 31)
    }

    @Test func epochSecondsAndMillisecondsAreEquivalent() throws {
        let seconds = try JSONDecoder.netxDefault().decode(Dated.self, from: Data("{\"date\": 1706696430}".utf8))
        let millis = try JSONDecoder.netxDefault().decode(Dated.self, from: Data("{\"date\": 1706696430000}".utf8))
        #expect(seconds.date == millis.date)
        #expect(seconds.date.timeIntervalSince1970 == 1_706_696_430)
    }

    @Test func unparsableDateFails() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder.netxDefault().decode(Dated.self, from: Data("{\"date\": \"yesterday\"}".utf8))
        }
    }

    struct Person: Codable, Equatable {
        var firstName: String
    }

    @Test func customDecoderConfigurationIsUsed() async throws {
        let snakeClient = TestSupport.makeClient {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            $0.jsonDecoder = decoder
        }
        server.stub("GET", "/person", .text("{\"first_name\": \"Ada\"}"))
        let person: Person = try await snakeClient.performURLRequest(TestRouter(server: server, path: "person"))
        #expect(person == Person(firstName: "Ada"))
    }

    @Test func rawResponseExposesEverything() async throws {
        server.stub("GET", "/raw", .json(Item(id: 9, name: "nine"), headers: ["X-Request-Id": "abc"]))
        let response = try await client.performRawRequest(TestRouter(server: server, path: "raw"))
        #expect(response.statusCode == 200)
        #expect(response.header("x-request-id") == "abc")
        #expect(response.isSuccess)
        #expect(!response.isFromCache)
        #expect(response.duration >= 0)
        let item: Item = try response.decode()
        #expect(item.id == 9)
    }

    @Test func mockRequestLoadsFixtureFromBundle() async throws {
        let fitment: FitmentModel = try await client.performMockURLRequest(jsonFileName: "fitment-mocked", bundle: .module)
        #expect(fitment.front != nil)
        #expect(fitment.rear != nil)
        #expect(fitment.brandID != nil)
        let frontCodes = try #require(fitment.front?.ipCodes)
        #expect(!frontCodes.isEmpty)
    }

    @Test func missingMockFileThrows() async {
        let error = await #expect(throws: NetXError.self) {
            let _: Item = try await client.performMockURLRequest(jsonFileName: "does-not-exist", bundle: .module)
        }
        #expect(error?.isGenericError == true)
        #expect(error?.errorDescription == "No json file found!")
    }

    @Test func serverSentEventPayloadDecodes() throws {
        let event = ServerSentEvent(data: "{\"id\": 2, \"name\": \"two\"}")
        let item: Item = try event.decodeData()
        #expect(item == Item(id: 2, name: "two"))
        #expect(throws: NetXError.self) {
            let _: Item = try ServerSentEvent(data: nil).decodeData()
        }
    }

    @Test func optionalRawTypesPassThrough() async throws {
        let payload = Data([0x01, 0x02, 0x03])
        server.stub("GET", "/blob", MockResponse(status: 200, body: payload))
        server.stub("GET", "/text", .text("plain"))
        let data: Data? = try await client.performURLRequest(TestRouter(server: server, path: "blob"))
        let text: String? = try await client.performURLRequest(TestRouter(server: server, path: "text"))
        #expect(data == payload)
        #expect(text == "plain")
    }
}
