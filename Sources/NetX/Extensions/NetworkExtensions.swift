//
//  NetworkExtensions.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 21/09/22.
//

import Foundation

extension HTTPURLResponse {
    func isResponseOK() -> Bool {
        return (200...299).contains(statusCode)
    }

    func isResponseInSequence(sequence: [Int]) -> Bool {
        return sequence.contains(statusCode)
    }

    func isUnauthorized() -> Bool {
        return statusCode == 401
    }

    /// `allHeaderFields` converted to a `[String: String]` dictionary.
    var stringHeaders: [String: String] {
        var result: [String: String] = [:]
        for (key, value) in allHeaderFields {
            guard let name = key as? String else { continue }
            result[name] = "\(value)"
        }
        return result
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

extension URLComponents {
    mutating func setQueryItems(with parameters: [String: String]) {
        self.queryItems = parameters
            .sorted { $0.key < $1.key }
            .map { URLQueryItem(name: $0.key, value: $0.value) }
    }
}

extension Dictionary where Key == String {

    /// Pretty printed JSON representation (base64 payloads are elided). Falls back to a readable list.
    func logInfo() -> String {
        var sanitized: [String: Any] = [:]
        for (key, value) in self {
            if key.lowercased().hasPrefix("base64"), value is String {
                sanitized[key] = "Some data..."
            } else {
                sanitized[key] = value
            }
        }

        if JSONSerialization.isValidJSONObject(sanitized),
           let data = try? JSONSerialization.data(withJSONObject: sanitized, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }

        return logInfoReadable()
    }

    private func logInfoReadable() -> String {
        guard !isEmpty else { return "{}" }
        var str = "\n"
        for (key, value) in self.sorted(by: { $0.key < $1.key }) {
            str += "   \(key) : \(value);\n"
        }
        str.removeLast(1)
        return str
    }
}

extension Data {

    var rawResponse: String? {
        return self.toLogString
    }

    func toJSON(options: JSONSerialization.ReadingOptions = .allowFragments) -> Any? {
        return try? JSONSerialization.jsonObject(with: self, options: options)
    }

    func toString() -> String? {
        return String(data: self, encoding: .utf8)
    }

    var toLogString: String? {
        if let json = toJSON() as? [String: Any] {
            return json.logInfo()
        }
        if let array = toJSON() as? [Any],
           let data = try? JSONSerialization.data(withJSONObject: array, options: [.prettyPrinted]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return toString()
    }
}
