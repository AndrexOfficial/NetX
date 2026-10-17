//
//  RequestBuilder.swift
//  NetX
//

import Foundation

/// Pure function turning an ``APIConfiguration`` into a `URLRequest`.
enum RequestBuilder {

    static func makeRequest(router: APIConfiguration, configuration: RequestClientConfigurator) throws(NetXError) -> URLRequest {
        let url = try makeURL(router: router)
        var request = URLRequest(url: url,
                                 cachePolicy: configuration.cachePolicy,
                                 timeoutInterval: router.requestTimeout ?? configuration.timeoutInterval)
        request.httpMethod = router.urlMethod.rawValue

        if #available(iOS 18, *), configuration.allowsPersistentDNS {
            request.allowsPersistentDNS = true
        }

        router.commonHeaders?.forEach { key, value in
            request.setValue(value, forHTTPHeaderField: key)
        }
        router.customHeaders?.forEach { field, value in
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.applyAuthorization(from: router)

        try encodeBody(into: &request, router: router, configuration: configuration)
        return request
    }

    static func makeURL(router: APIConfiguration) throws(NetXError) -> URL {
        // Since iOS 17 `URL(string:)` percent-encodes almost anything, so also require a scheme (https, wss, file...).
        guard let baseURL = URL(string: router.baseURL), let scheme = baseURL.scheme, !scheme.isEmpty else {
            throw .networkFailed(reason: .badUrl)
        }

        var url = baseURL
        if let path = router.path, !path.isEmpty {
            url = baseURL.appendingPathComponent(path)
        }

        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw .networkFailed(reason: .badUrl)
        }

        if let encodedPath = router.encodedPath, !encodedPath.isEmpty {
            components.percentEncodedPath += encodedPath
        }

        var queryItems: [URLQueryItem] = components.queryItems ?? []
        if let parameters = router.urlParameters {
            queryItems += parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        if let extraItems = router.urlQueryItems {
            queryItems += extraItems
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }

        guard let finalURL = components.url else {
            throw .networkFailed(reason: .badUrl)
        }

        guard !router.needsURLEncoding else { return finalURL }

        // Legacy behaviour: keep the URL readable, escaping spaces only.
        let decoded = finalURL.absoluteString.removingPercentEncoding ?? finalURL.absoluteString
        return URL(string: decoded.replacingOccurrences(of: " ", with: "%20")) ?? finalURL
    }

    private static func encodeBody(into request: inout URLRequest, router: APIConfiguration, configuration: RequestClientConfigurator) throws(NetXError) {
        if let multipart = router.multipartFormDataBody {
            let boundary = MultipartFormData.makeBoundary()
            request.httpBody = multipart.encodedBody(boundary: boundary)
            request.setValue(multipart.contentType(boundary: boundary), forHTTPHeaderField: HTTPHeaderField.contentType.rawValue)
            return
        }

        if let body = router.body {
            guard JSONSerialization.isValidJSONObject(body) else {
                throw .networkFailed(reason: .invalidParameters(BodyEncodingFailure.invalidJSONObject))
            }
            do {
                request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
            } catch {
                throw .networkFailed(reason: .jsonParsingError(error))
            }
            request.setValueIfAbsent(ContentType.json.rawValue, forHTTPHeaderField: HTTPHeaderField.contentType.rawValue)
            return
        }

        if let encodable = router.encodableBody {
            do {
                request.httpBody = try configuration.jsonEncoder.encode(AnyEncodable(encodable))
            } catch {
                throw .networkFailed(reason: .encodingError(error))
            }
            request.setValueIfAbsent(ContentType.json.rawValue, forHTTPHeaderField: HTTPHeaderField.contentType.rawValue)
            return
        }

        if let form = router.encodedBody {
            request.httpBody = FormURLEncoder.encode(form)
            request.setValueIfAbsent("\(ContentType.formUrlEncoded.rawValue); charset=utf-8", forHTTPHeaderField: HTTPHeaderField.contentType.rawValue)
            return
        }

        if let data = router.bodyAsData {
            request.httpBody = data
        }
    }
}

enum BodyEncodingFailure: Error, Sendable {
    case invalidJSONObject
}

/// Type-erased `Encodable`.
struct AnyEncodable: Encodable {
    let value: any Encodable

    init(_ value: any Encodable) {
        self.value = value
    }

    func encode(to encoder: any Encoder) throws {
        try value.encode(to: encoder)
    }
}

/// `application/x-www-form-urlencoded` encoder (RFC 3986 escaping, keys sorted for stable output).
enum FormURLEncoder {
    private static let allowedCharacters: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._*")
        return set
    }()

    static func encode(_ parameters: [String: String]) -> Data {
        let pairs = parameters
            .sorted { $0.key < $1.key }
            .map { "\(escape($0.key))=\(escape($0.value))" }
        return Data(pairs.joined(separator: "&").utf8)
    }

    static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: allowedCharacters) ?? value
    }
}
