//
//  URLRequest+Headers.swift
//
//
//  Created by Franco Michele, IT on 13/01/23.
//

import Foundation

extension URLRequest {
    /// Applies common, custom and authorization headers from the router.
    mutating func setHeaders(from router: APIConfiguration, isMultipartFormData: Bool, boundary: String? = nil) {
        router.commonHeaders?.forEach { key, value in
            setValue(value, forHTTPHeaderField: key)
        }

        router.customHeaders?.forEach { field, value in
            setValue(value, forHTTPHeaderField: field)
        }

        applyAuthorization(from: router)

        if isMultipartFormData, let boundary {
            setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: HTTPHeaderField.contentType.rawValue)
        }
    }

    /// Sets the `Authorization` header from ``APIConfiguration/authToken`` when ``APIConfiguration/needAuth`` is `true`
    /// and the header has not been provided explicitly through common/custom headers.
    mutating func applyAuthorization(from router: APIConfiguration) {
        guard router.needAuth, let token = router.authToken, !token.isEmpty else { return }
        guard value(forHTTPHeaderField: HTTPHeaderField.authentication.rawValue) == nil else { return }
        setValue(router.authorizationScheme.headerValue(for: token), forHTTPHeaderField: HTTPHeaderField.authentication.rawValue)
    }

    /// Sets the header only when it is not already present.
    mutating func setValueIfAbsent(_ value: String, forHTTPHeaderField field: String) {
        guard self.value(forHTTPHeaderField: field) == nil else { return }
        setValue(value, forHTTPHeaderField: field)
    }

    /// The HTTP method as ``HttpMethod``.
    public var httpMethodValue: HttpMethod? {
        httpMethod.flatMap { HttpMethod(rawValue: $0.uppercased()) }
    }
}

extension URLRequest {
    /// Set a multipart/form-data HTTP body from a `MultipartFormData` instance
    /// - Parameters:
    ///   - formData: The `MultipartFormData` instance containing fields and files.
    ///   - boundary: The multipart boundary string.
    mutating func setMultipartFormDataBody(formData: MultipartFormData, boundary: String) {
        httpBody = formData.encodedBody(boundary: boundary)
        setValue(formData.contentType(boundary: boundary), forHTTPHeaderField: HTTPHeaderField.contentType.rawValue)
    }
}

extension URLRequest {
    /// A `curl` command reproducing this request, handy for bug reports. Sensitive headers are redacted.
    /// - Parameter maxBodyLength: bodies longer than this (in bytes) are replaced by a placeholder; `nil` keeps them whole.
    public func cURLCommand(redacting redactedHeaders: Set<String> = NetXLogger.defaultRedactedHeaders, maxBodyLength: Int? = nil) -> String {
        var components = ["curl"]

        if let method = httpMethod, method != "GET" {
            components.append("-X \(method)")
        }

        let redacted = redactedHeaders.map { $0.lowercased() }
        for (field, value) in (allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) {
            let shownValue = redacted.contains(field.lowercased()) ? "<redacted>" : value
            components.append("-H '\(field): \(Self.shellEscape(shownValue))'")
        }

        if let body = httpBody, !body.isEmpty {
            if let maxBodyLength, body.count > maxBodyLength {
                components.append("--data-binary '<\(body.count) bytes omitted>'")
            } else if let text = String(data: body, encoding: .utf8) {
                components.append("--data-binary '\(Self.shellEscape(text))'")
            } else {
                components.append("--data-binary '<\(body.count) bytes>'")
            }
        }

        components.append("'\(url?.absoluteString ?? "")'")
        return components.joined(separator: " \\\n\t")
    }

    private static func shellEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "'\\''")
    }
}
