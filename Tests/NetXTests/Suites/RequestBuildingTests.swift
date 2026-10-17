import Foundation
import Testing
@testable import NetX

@Suite("Request building", .tags(.building))
struct RequestBuildingTests {
    let configuration = TestSupport.makeConfigurator()

    @Test("Base URL and path compose correctly", arguments: [
        (base: "https://api.example.com/", path: "users/42", expected: "https://api.example.com/users/42"),
        (base: "https://api.example.com", path: "users/42", expected: "https://api.example.com/users/42"),
        (base: "https://api.example.com/v1", path: "users", expected: "https://api.example.com/v1/users"),
        (base: "https://api.example.com/v1/", path: nil, expected: "https://api.example.com/v1/")
    ])
    func composesURL(_ testCase: (base: String, path: String?, expected: String)) throws {
        let router = TestRouter(baseURL: testCase.base, path: testCase.path)
        let request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        #expect(request.url?.absoluteString == testCase.expected)
        #expect(request.httpMethod == "GET")
    }

    @Test func queryParametersAreSortedAndPlusIsEscaped() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "search").with {
            $0.urlParameters = ["b": "2", "a": "1 + 1"]
        }
        let url = try RequestBuilder.makeURL(router: router)
        #expect(url.absoluteString == "https://api.example.com/search?a=1%20%2B%201&b=2")
    }

    @Test func extraQueryItemsAllowRepeatedKeys() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "items").with {
            $0.urlParameters = ["page": "1"]
            $0.urlQueryItems = [URLQueryItem(name: "id", value: "1"), URLQueryItem(name: "id", value: "2")]
        }
        let url = try RequestBuilder.makeURL(router: router)
        #expect(url.query == "page=1&id=1&id=2")
    }

    @Test func encodedPathIsAppendedVerbatim() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "files").with {
            $0.encodedPath = "/a%2Fb"
        }
        let url = try RequestBuilder.makeURL(router: router)
        #expect(url.absoluteString == "https://api.example.com/files/a%2Fb")
    }

    @Test("Base URLs without a scheme are rejected", arguments: ["", "not a url", "api.example.com/v1", "   "])
    func invalidBaseURLThrowsBadURL(base: String) {
        let router = TestRouter(baseURL: base, path: nil)
        let error = #expect(throws: NetXError.self) {
            try RequestBuilder.makeURL(router: router)
        }
        guard case .networkFailed(reason: .badUrl)? = error else {
            Issue.record("Expected badUrl, got \(String(describing: error))")
            return
        }
        #expect(error?.errorDescription == "The request URL is not valid.")
    }

    @Test func legacyURLEncodingKeepsCharactersReadable() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "search").with {
            $0.urlParameters = ["q": "a b/c"]
            $0.needsURLEncoding = false
        }
        let url = try RequestBuilder.makeURL(router: router)
        #expect(url.absoluteString == "https://api.example.com/search?q=a%20b/c")
    }

    @Test func headersAreMergedAndJSONContentTypeDefaults() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "items").with {
            $0.urlMethod = .post
            $0.commonHeaders = ["Accept": "application/json", "X-Common": "1"]
            $0.customHeaders = [("X-Custom", "2"), ("X-Common", "override")]
            $0.jsonBody = ["name": "Swift"]
        }
        let request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        #expect(request.value(forHTTPHeaderField: "X-Common") == "override")
        #expect(request.value(forHTTPHeaderField: "X-Custom") == "2")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(request.httpBody)
        let json = try JSONSerialization.jsonObject(with: body) as? [String: String]
        #expect(json == ["name": "Swift"])
    }

    @Test func explicitContentTypeIsNotOverridden() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "items").with {
            $0.urlMethod = .post
            $0.commonHeaders = ["Content-Type": "application/vnd.api+json"]
            $0.jsonBody = ["a": "b"]
        }
        let request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/vnd.api+json")
    }

    @Test("Authorization header follows the scheme", arguments: [
        (scheme: AuthorizationScheme.bearer, expected: "Bearer token-1"),
        (scheme: .basic, expected: "Basic token-1"),
        (scheme: .raw, expected: "token-1"),
        (scheme: .custom(prefix: "Token"), expected: "Token token-1")
    ])
    func authorizationScheme(_ testCase: (scheme: AuthorizationScheme, expected: String)) throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "me").with {
            $0.needAuth = true
            $0.tokenStore = TokenStore(token: "token-1")
            $0.authorizationScheme = testCase.scheme
        }
        let request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        #expect(request.value(forHTTPHeaderField: "Authorization") == testCase.expected)
    }

    @Test func explicitAuthorizationHeaderWins() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "me").with {
            $0.needAuth = true
            $0.tokenStore = TokenStore(token: "token-1")
            $0.customHeaders = [("Authorization", "Custom abc")]
        }
        let request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Custom abc")
    }

    @Test func noAuthorizationWithoutNeedAuth() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "me").with {
            $0.tokenStore = TokenStore(token: "token-1")
        }
        let request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func encodableBodyUsesConfiguredEncoder() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "items").with {
            $0.urlMethod = .post
            $0.encodableValue = Item(id: 3, name: "three")
        }
        let request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        let decoded = try JSONDecoder().decode(Item.self, from: try #require(request.httpBody))
        #expect(decoded == Item(id: 3, name: "three"))
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func formBodyIsEscapedAndSorted() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "login").with {
            $0.urlMethod = .post
            $0.encodedBody = ["username": "mario rossi", "password": "p&ss=w0rd+", "a": "b"]
        }
        let request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body == "a=b&password=p%26ss%3Dw0rd%2B&username=mario%20rossi")
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-www-form-urlencoded") == true)
    }

    @Test func rawBodyIsSentAsIs() throws {
        let payload = Data([0x00, 0x01, 0xFF])
        let router = TestRouter(baseURL: "https://api.example.com", path: "blob").with {
            $0.urlMethod = .put
            $0.bodyAsData = payload
        }
        let request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        #expect(request.httpBody == payload)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == nil)
    }

    @Test func requestTimeoutOverridesConfiguration() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "slow").with { $0.requestTimeout = 42 }
        let request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        #expect(request.timeoutInterval == 42)

        let defaultRequest = try RequestBuilder.makeRequest(router: TestRouter(baseURL: "https://api.example.com", path: "fast"), configuration: configuration)
        #expect(defaultRequest.timeoutInterval == configuration.timeoutInterval)
    }

    @Test func persistentDNSOptInOnIOS18() throws {
        let configuration = TestSupport.makeConfigurator { $0.allowsPersistentDNS = true }
        let request = try RequestBuilder.makeRequest(router: TestRouter(baseURL: "https://api.example.com", path: nil), configuration: configuration)
        if #available(iOS 18, *) {
            #expect(request.allowsPersistentDNS)
        }
    }

    @Test func curlCommandRedactsSecrets() throws {
        let router = TestRouter(baseURL: "https://api.example.com", path: "items").with {
            $0.urlMethod = .post
            $0.needAuth = true
            $0.tokenStore = TokenStore(token: "super-secret")
            $0.customHeaders = [("X-Api-Key", "key-123")]
            $0.jsonBody = ["name": "it's"]
        }
        let request = try RequestBuilder.makeRequest(router: router, configuration: configuration)
        let curl = request.cURLCommand()
        Attachment.record(curl, named: "request.curl")
        #expect(curl.hasPrefix("curl"))
        #expect(curl.contains("-X POST"))
        #expect(curl.contains("Authorization: <redacted>"))
        #expect(curl.contains("X-Api-Key: <redacted>"))
        #expect(!curl.contains("super-secret"))
        #expect(!curl.contains("key-123"))
        #expect(curl.contains("--data-binary"))
        #expect(curl.contains("https://api.example.com/items"))
    }

    @Test("Idempotent and safe methods", arguments: HttpMethod.allCases)
    func methodClassification(method: HttpMethod) {
        switch method {
        case .get, .head, .options:
            #expect(method.isIdempotent && method.isSafe)
        case .put, .delete:
            #expect(method.isIdempotent && !method.isSafe)
        case .post, .patch:
            #expect(!method.isIdempotent && !method.isSafe)
        }
    }
}

@Suite("Multipart form data", .tags(.building))
struct MultipartFormDataTests {

    @Test func encodesFieldsAndFilesWithExplicitMIMEType() throws {
        var form = MultipartFormData()
        form.addField(key: "title", value: "Hello")
        form.addFile(key: "doc", data: Data("%PDF-1.4".utf8), fileName: "report.bin", mimeType: "application/pdf")

        let boundary = "BOUNDARY"
        let body = String(decoding: form.encodedBody(boundary: boundary), as: UTF8.self)

        #expect(body.hasPrefix("--BOUNDARY\r\n"))
        #expect(body.contains("Content-Disposition: form-data; name=\"title\"\r\n\r\nHello\r\n"))
        #expect(body.contains("Content-Disposition: form-data; name=\"doc\"; filename=\"report.bin\"\r\n"))
        #expect(body.contains("Content-Type: application/pdf\r\n\r\n%PDF-1.4\r\n"))
        #expect(body.hasSuffix("--BOUNDARY--\r\n"))
        #expect(form.contentType(boundary: boundary) == "multipart/form-data; boundary=BOUNDARY")
    }

    @Test("MIME type is resolved from the file name when not provided", arguments: [
        ("photo.jpg", "image/jpeg"), ("photo.PNG", "image/png"), ("data.json", "application/json"), ("notes.pdf", "application/pdf")
    ])
    func resolvesMIMEType(_ testCase: (fileName: String, expected: String)) {
        let file = MultipartFormData.File(key: "f", data: Data([0x00]), fileName: testCase.fileName)
        #expect(file.resolvedMIMEType == testCase.expected)
    }

    @Test func sniffsMIMETypeFromMagicBytes() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(png.sniffedMIMEType == "image/png")
        let file = MultipartFormData.File(key: "f", data: png, fileName: "noextension")
        #expect(file.resolvedMIMEType == "image/png")
        #expect(Data("plain text".utf8).sniffedMIMEType == nil)
    }

    @Test func escapesQuotesInNames() {
        var form = MultipartFormData()
        form.addField(key: "na\"me", value: "v")
        let body = String(decoding: form.encodedBody(boundary: "B"), as: UTF8.self)
        #expect(body.contains("name=\"na\\\"me\""))
    }

    @Test func requestBuilderSetsBoundaryHeader() throws {
        var form = MultipartFormData()
        form.addField(key: "a", value: "b")
        let router = TestRouter(baseURL: "https://api.example.com", path: "upload").with {
            $0.urlMethod = .post
            $0.multipartFormDataBody = form
        }
        let request = try RequestBuilder.makeRequest(router: router, configuration: TestSupport.makeConfigurator())
        let contentType = try #require(request.value(forHTTPHeaderField: "Content-Type"))
        #expect(contentType.hasPrefix("multipart/form-data; boundary=NetX-"))
        let boundary = contentType.replacingOccurrences(of: "multipart/form-data; boundary=", with: "")
        #expect(String(decoding: try #require(request.httpBody), as: UTF8.self).contains("--\(boundary)--"))
    }
}
