//
//  ResponseCache.swift
//  NetX
//

import Foundation

/// A response stored by ``ResponseCache``.
public struct CachedResponse: Sendable, Hashable {
    public let data: Data
    public let statusCode: Int
    public let headers: [String: String]
    public let url: URL?
    public let mimeType: String?
    public let storedAt: Date

    public init(data: Data, statusCode: Int, headers: [String: String], url: URL?, mimeType: String?, storedAt: Date = Date()) {
        self.data = data
        self.statusCode = statusCode
        self.headers = headers
        self.url = url
        self.mimeType = mimeType
        self.storedAt = storedAt
    }

    init(_ raw: RawResponse, storedAt: Date = Date()) {
        self.init(data: raw.data, statusCode: raw.statusCode, headers: raw.headers, url: raw.url, mimeType: raw.mimeType, storedAt: storedAt)
    }

    public func header(_ name: String) -> String? {
        if let exact = headers[name] { return exact }
        let lowercased = name.lowercased()
        return headers.first { $0.key.lowercased() == lowercased }?.value
    }

    public var etag: String? { header(HTTPHeaderField.etag.rawValue) }
    public var lastModified: String? { header(HTTPHeaderField.lastModified.rawValue) }

    public func age(at now: Date = Date()) -> TimeInterval {
        max(0, now.timeIntervalSince(storedAt))
    }

    /// `max-age` directive of the `Cache-Control` header, when present.
    public var cacheControlMaxAge: TimeInterval? {
        guard let cacheControl = header(HTTPHeaderField.cacheControl.rawValue) else { return nil }
        for directive in cacheControl.split(separator: ",") {
            let trimmed = directive.trimmingCharacters(in: .whitespaces).lowercased()
            if trimmed.hasPrefix("max-age="), let seconds = TimeInterval(trimmed.dropFirst("max-age=".count)) {
                return seconds
            }
        }
        return nil
    }

    /// `false` when the server forbids storing the response (`Cache-Control: no-store`).
    public var isStorable: Bool {
        guard let cacheControl = header(HTTPHeaderField.cacheControl.rawValue)?.lowercased() else { return true }
        return !cacheControl.contains("no-store")
    }

    /// Whether the entry is fresh: younger than `maxAge`, or than the server's `max-age` when `maxAge` is `nil`.
    public func isFresh(maxAge: TimeInterval?, now: Date = Date()) -> Bool {
        guard let limit = maxAge ?? cacheControlMaxAge else { return true }
        return age(at: now) <= limit
    }
}

/// In-memory, LRU response cache owned by ``URLRequestClient``.
public actor ResponseCache {

    public struct Configuration: Sendable, Hashable {
        public var countLimit: Int
        /// Maximum total size of cached bodies, in bytes.
        public var totalCostLimit: Int

        public init(countLimit: Int = 100, totalCostLimit: Int = 20 * 1024 * 1024) {
            self.countLimit = max(1, countLimit)
            self.totalCostLimit = max(1, totalCostLimit)
        }
    }

    private struct Entry {
        var response: CachedResponse
        var lastAccess: Date
        var cost: Int
    }

    public let configuration: Configuration
    private var entries: [String: Entry] = [:]
    private var totalCost = 0

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    public var count: Int { entries.count }

    public var keys: [String] { Array(entries.keys) }

    /// Returns the entry for `key` when it is fresh (see ``CachedResponse/isFresh(maxAge:now:)``).
    public func response(for key: String, maxAge: TimeInterval?, now: Date = Date()) -> CachedResponse? {
        guard var entry = entries[key] else { return nil }
        guard entry.response.isFresh(maxAge: maxAge, now: now) else {
            remove(key)
            return nil
        }
        entry.lastAccess = now
        entries[key] = entry
        return entry.response
    }

    /// Returns the entry for `key` regardless of the server freshness, as long as it is younger than `maxAge` (any age when `nil`).
    public func staleResponse(for key: String, maxAge: TimeInterval? = nil, now: Date = Date()) -> CachedResponse? {
        guard var entry = entries[key] else { return nil }
        if let maxAge, entry.response.age(at: now) > maxAge {
            return nil
        }
        entry.lastAccess = now
        entries[key] = entry
        return entry.response
    }

    public func store(_ response: CachedResponse, for key: String) {
        guard response.isStorable else { return }
        remove(key)
        let cost = response.data.count
        guard cost <= configuration.totalCostLimit else { return }
        entries[key] = Entry(response: response, lastAccess: response.storedAt, cost: cost)
        totalCost += cost
        evictIfNeeded()
    }

    /// Re-stamps an entry as just validated (used after a `304 Not Modified`).
    public func refresh(_ key: String, now: Date = Date()) {
        guard let entry = entries[key] else { return }
        let refreshed = CachedResponse(data: entry.response.data, statusCode: entry.response.statusCode, headers: entry.response.headers,
                                       url: entry.response.url, mimeType: entry.response.mimeType, storedAt: now)
        entries[key] = Entry(response: refreshed, lastAccess: now, cost: entry.cost)
    }

    public func remove(_ key: String) {
        if let removed = entries.removeValue(forKey: key) {
            totalCost -= removed.cost
        }
    }

    public func removeAll() {
        entries.removeAll()
        totalCost = 0
    }

    private func evictIfNeeded() {
        while entries.count > configuration.countLimit || totalCost > configuration.totalCostLimit {
            guard let victim = entries.min(by: { $0.value.lastAccess < $1.value.lastAccess }) else { return }
            remove(victim.key)
        }
    }
}
