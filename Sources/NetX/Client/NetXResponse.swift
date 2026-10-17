//
//  NetXResponse.swift
//  NetX
//

import Foundation

/// Sendable snapshot of an HTTP exchange produced by the transport layer.
struct RawResponse: Sendable {
    let data: Data
    let statusCode: Int
    let headers: [String: String]
    let url: URL?
    let mimeType: String?
    let transportMetrics: TransportMetrics?

    init(data: Data, response: HTTPURLResponse, transportMetrics: TransportMetrics? = nil) {
        self.data = data
        self.statusCode = response.statusCode
        self.headers = response.stringHeaders
        self.url = response.url
        self.mimeType = response.mimeType
        self.transportMetrics = transportMetrics
    }

    init(data: Data, statusCode: Int, headers: [String: String], url: URL?, mimeType: String?, transportMetrics: TransportMetrics? = nil) {
        self.data = data
        self.statusCode = statusCode
        self.headers = headers
        self.url = url
        self.mimeType = mimeType
        self.transportMetrics = transportMetrics
    }

    init(_ cached: CachedResponse) {
        self.init(data: cached.data, statusCode: cached.statusCode, headers: cached.headers, url: cached.url, mimeType: cached.mimeType)
    }

    /// Case-insensitive header lookup.
    func header(_ name: String) -> String? {
        if let exact = headers[name] { return exact }
        let lowercased = name.lowercased()
        return headers.first { $0.key.lowercased() == lowercased }?.value
    }
}

/// Complete, decodable-agnostic result of a request: body, status, headers and timings.
public struct NetXResponse: Sendable {
    public let data: Data
    public let statusCode: Int
    public let headers: [String: String]
    public let url: URL?
    public let mimeType: String?
    /// Wall-clock time from the start of the call to the final response, retries included.
    public let duration: TimeInterval
    public let isFromCache: Bool
    /// `true` when the call joined an identical in-flight request instead of hitting the network.
    public let wasDeduplicated: Bool
    public let retryCount: Int
    /// `URLSessionTaskMetrics` details (iOS 15+ only).
    public let transportMetrics: TransportMetrics?

    public init(data: Data, statusCode: Int, headers: [String: String], url: URL?, mimeType: String?, duration: TimeInterval,
                isFromCache: Bool = false, wasDeduplicated: Bool = false, retryCount: Int = 0, transportMetrics: TransportMetrics? = nil) {
        self.data = data
        self.statusCode = statusCode
        self.headers = headers
        self.url = url
        self.mimeType = mimeType
        self.duration = duration
        self.isFromCache = isFromCache
        self.wasDeduplicated = wasDeduplicated
        self.retryCount = retryCount
        self.transportMetrics = transportMetrics
    }

    init(raw: RawResponse, duration: TimeInterval, isFromCache: Bool = false, wasDeduplicated: Bool = false, retryCount: Int = 0) {
        self.init(data: raw.data, statusCode: raw.statusCode, headers: raw.headers, url: raw.url, mimeType: raw.mimeType,
                  duration: duration, isFromCache: isFromCache, wasDeduplicated: wasDeduplicated, retryCount: retryCount,
                  transportMetrics: raw.transportMetrics)
    }

    public var isSuccess: Bool { (200...299).contains(statusCode) }

    /// Case-insensitive header lookup.
    public func header(_ name: String) -> String? {
        if let exact = headers[name] { return exact }
        let lowercased = name.lowercased()
        return headers.first { $0.key.lowercased() == lowercased }?.value
    }

    /// Body as UTF-8 text.
    public var text: String? { String(data: data, encoding: .utf8) }

    /// Decodes the body.
    public func decode<T: Decodable>(_ type: T.Type = T.self, using decoder: JSONDecoder = .netxDefault()) throws -> T {
        try ResponseDecoder(decoder: decoder).decode(type, from: data, statusCode: statusCode)
    }
}

/// Stable fingerprint of a request, used as cache key and in-flight deduplication key.
public enum RequestFingerprint {
    /// Headers that take part in the fingerprint by default: everything that identifies the caller or changes the
    /// representation the server returns. Tracing headers (request ids, timestamps) are deliberately excluded so that
    /// they do not defeat deduplication and caching.
    public static let defaultHeaderFields: Set<String> = [
        "authorization", "proxy-authorization", "x-auth-token", "x-api-key", "cookie",
        "accept", "accept-language", "accept-encoding", "content-type",
        "range", "if-range", "if-none-match", "if-modified-since"
    ]

    /// Stable key for `request`: method, URL, the selected headers and the body.
    public static func make(for request: URLRequest, headerFields: Set<String> = RequestFingerprint.defaultHeaderFields) -> String {
        var hasher = FNV1a()
        let method = request.httpMethod ?? "GET"
        let url = request.url?.absoluteString ?? ""
        hasher.combine(method)
        hasher.combine(url)
        for (key, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key })
        where headerFields.contains(key.lowercased()) {
            hasher.combine(key.lowercased())
            hasher.combine(value)
        }
        if let body = request.httpBody {
            hasher.combine(body)
        }
        return "\(method) \(url)#\(String(hasher.digest, radix: 16))"
    }
}

/// FNV-1a 64 bit hash. On iOS 26+ bytes are read through a `RawSpan` (bounds-checked, no unsafe pointers).
struct FNV1a {
    private(set) var digest: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func combine(_ byte: UInt8) {
        digest ^= UInt64(byte)
        digest = digest &* 0x0000_0100_0000_01b3
    }

    mutating func combine(_ string: String) {
        for byte in string.utf8 { combine(byte) }
        combine(0x1F)
    }

    mutating func combine(_ data: Data) {
        if #available(iOS 26, *) {
            data.withBytes { (span: RawSpan) in
                for offset in 0..<span.byteCount {
                    combine(span.unsafeLoad(fromByteOffset: offset, as: UInt8.self))
                }
            }
        } else {
            data.withUnsafeBytes { buffer in
                for byte in buffer { combine(byte) }
            }
        }
    }
}
