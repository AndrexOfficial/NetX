//
//  NetXLogger.swift
//  NetX
//

import Foundation
import os

/// Verbosity of ``NetXLogger``.
public enum NetXLogLevel: Int, Sendable, Comparable, CaseIterable {
    case off = 0
    /// Failures only.
    case error
    /// One line per request and per response.
    case info
    /// Headers (sensitive values hidden), bodies (truncated) and a `curl` reproduction of each request.
    case debug

    public static func < (lhs: NetXLogLevel, rhs: NetXLogLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Structured logger. iOS 14+ writes through `os.Logger` (Console.app, filterable by subsystem and category);
/// iOS 13 uses `os_log`. Header values listed in ``redactedHeaders`` are never printed.
public struct NetXLogger: Sendable {

    public static let defaultRedactedHeaders: Set<String> = [
        "authorization", "proxy-authorization", "x-api-key", "x-auth-token", "cookie", "set-cookie"
    ]

    public var level: NetXLogLevel
    public var redactedHeaders: Set<String>
    public var maxBodyLength: Int
    public var subsystem: String
    public var category: String
    /// Query strings often carry signatures or tokens: they are logged only at `.debug` unless this is `true`.
    public var includesQueryInInfoLogs: Bool

    public init(level: NetXLogLevel = .info,
                redactedHeaders: Set<String> = NetXLogger.defaultRedactedHeaders,
                maxBodyLength: Int = 4_000,
                subsystem: String = NetX.subsystem,
                category: String = "network",
                includesQueryInInfoLogs: Bool = false) {
        self.level = level
        self.redactedHeaders = Set(redactedHeaders.map { $0.lowercased() })
        self.maxBodyLength = maxBodyLength
        self.subsystem = subsystem
        self.category = category
        self.includesQueryInInfoLogs = includesQueryInInfoLogs
    }

    /// URL as shown in `.info` lines: the query is stripped unless ``includesQueryInInfoLogs`` is set or the
    /// logger runs at `.debug`.
    func displayURL(_ url: URL?) -> String {
        guard let url else { return "<no url>" }
        if includesQueryInInfoLogs || isEnabled(.debug) || url.query == nil { return url.absoluteString }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        return (components?.url?.absoluteString ?? url.absoluteString) + "?…"
    }

    func limited(to maximum: NetXLogLevel) -> NetXLogger {
        var copy = self
        copy.level = min(level, maximum)
        return copy
    }

    public func isEnabled(_ messageLevel: NetXLogLevel) -> Bool {
        messageLevel != .off && messageLevel <= level
    }

    public func error(_ message: @autoclosure () -> String) { write(.error, message()) }
    public func info(_ message: @autoclosure () -> String) { write(.info, message()) }
    public func debug(_ message: @autoclosure () -> String) { write(.debug, message()) }

    func write(_ messageLevel: NetXLogLevel, _ message: @autoclosure () -> String) {
        guard isEnabled(messageLevel) else { return }
        let text = message()
        if #available(iOS 14, *) {
            let logger = ModernLogStore.logger(subsystem: subsystem, category: category)
            switch messageLevel {
            case .error: logger.error("\(text, privacy: .public)")
            case .info: logger.info("\(text, privacy: .public)")
            case .debug: logger.debug("\(text, privacy: .public)")
            case .off: break
            }
        } else {
            let log = LegacyLogStore.log(subsystem: subsystem, category: category)
            let type: OSLogType = messageLevel == .error ? .error : (messageLevel == .info ? .info : .debug)
            os_log("%{public}@", log: log, type: type, text)
        }
    }

    // MARK: Request / response lines

    func logRequest(_ request: URLRequest, attempt: Int) {
        guard isEnabled(.info) else { return }
        let suffix = attempt > 0 ? " (retry #\(attempt))" : ""
        info("→ \(request.httpMethod ?? "GET") \(displayURL(request.url))\(suffix)")

        guard isEnabled(.debug) else { return }
        var details = "Request headers:\n\(hide(request.allHTTPHeaderFields ?? [:]).logInfo())"
        if let body = request.httpBody, !body.isEmpty {
            let contentType = request.value(forHTTPHeaderField: HTTPHeaderField.contentType.rawValue) ?? ""
            if contentType.hasPrefix("multipart/form-data") {
                details += "\nRequest body: [multipart/form-data, \(body.count) bytes]"
            } else {
                details += "\nRequest body:\n\(clip(body.toLogString ?? "<\(body.count) bytes>"))"
            }
        }
        details += "\n\(request.cURLCommand(redacting: redactedHeaders, maxBodyLength: maxBodyLength))"
        debug(details)
    }

    func logResponse(_ response: RawResponse, request: URLRequest, duration: TimeInterval, fromCache: Bool = false, deduplicated: Bool = false) {
        var flags: [String] = []
        if fromCache { flags.append("cache") }
        if deduplicated { flags.append("deduplicated") }
        let flagText = flags.isEmpty ? "" : " [\(flags.joined(separator: ", "))]"
        let line = "← \(response.statusCode) \(request.httpMethod ?? "GET") \(displayURL(response.url ?? request.url)) in \(Self.formatDuration(duration))\(flagText)"
        if (200...399).contains(response.statusCode) { info(line) } else { error(line) }

        guard isEnabled(.debug) else { return }
        var details = "Response headers:\n\(hide(response.headers).logInfo())"
        details += "\nResponse body:\n\(clip(response.data.toLogString ?? "<\(response.data.count) bytes>"))"
        if let metrics = response.transportMetrics { details += "\n\(metrics.summary)" }
        debug(details)
    }

    func logFailure(_ error: NetXError, request: URLRequest?, duration: TimeInterval) {
        self.error("✖︎ \(request?.httpMethod ?? "GET") \(displayURL(request?.url)) failed after \(Self.formatDuration(duration)): \(error.description)")
    }

    func hide(_ headers: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in headers {
            result[key] = redactedHeaders.contains(key.lowercased()) ? "<hidden>" : value
        }
        return result
    }

    private func clip(_ text: String) -> String {
        guard text.count > maxBodyLength else { return text }
        return String(text.prefix(maxBodyLength)) + "… [truncated, \(text.count) characters]"
    }

    /// Duration with a traffic-light marker: ✅ under 5s, ⚠️ under 10s, ❌ otherwise.
    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let marker: String
        switch seconds {
        case ..<5.0: marker = "✅"
        case ..<10.0: marker = "⚠️"
        default: marker = "❌"
        }
        if #available(iOS 16, *) {
            let text = Duration.seconds(seconds).formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow, fractionalPart: .show(length: 2)))
            return "\(text) \(marker)"
        }
        return String(format: "%.2fs %@", seconds, marker)
    }
}

@available(iOS 14, *)
private enum ModernLogStore {
    private static let loggers = Locked<[String: os.Logger]>([:])

    static func logger(subsystem: String, category: String) -> os.Logger {
        loggers.withLock { cache in
            let key = "\(subsystem)|\(category)"
            if let existing = cache[key] { return existing }
            let created = os.Logger(subsystem: subsystem, category: category)
            cache[key] = created
            return created
        }
    }
}

private enum LegacyLogStore {
    private static let logs = Locked<[String: OSLog]>([:])

    static func log(subsystem: String, category: String) -> OSLog {
        logs.withLock { cache in
            let key = "\(subsystem)|\(category)"
            if let existing = cache[key] { return existing }
            let created = OSLog(subsystem: subsystem, category: category)
            cache[key] = created
            return created
        }
    }
}
