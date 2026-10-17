//
//  ServerSentEvents.swift
//  NetX
//

import Foundation

/// A Server-Sent Event (WHATWG EventSource specification).
public struct ServerSentEvent: Sendable, Hashable {
    public var id: String?
    public var event: String?
    public var data: String?
    /// Reconnection delay suggested by the server, in milliseconds.
    public var retry: Int?
    /// Non-standard fields.
    public var other: [String: String]?

    public init(id: String? = nil, event: String? = nil, data: String? = nil, retry: Int? = nil, other: [String: String]? = nil) {
        self.id = id
        self.event = event
        self.data = data
        self.retry = retry
        self.other = other
    }

    /// Value of a non-standard `time` field, kept for compatibility with NetX 0.1.x.
    public var time: String? { other?["time"] }

    public var isEmpty: Bool {
        id == nil && event == nil && data == nil && retry == nil && (other?.isEmpty ?? true)
    }

    /// Decodes `data` as JSON.
    public func decodeData<T: Decodable>(_ type: T.Type = T.self, using decoder: JSONDecoder = .netxDefault()) throws -> T {
        guard let data else { throw NetXError.networkFailed(reason: .missingData) }
        do {
            return try decoder.decode(T.self, from: Data(data.utf8))
        } catch {
            throw NetXError.networkFailed(reason: .jsonParsingError(error))
        }
    }
}

/// Buffering strategy of the `AsyncThrowingStream`s produced by NetX (mirrors `AsyncStream.Continuation.BufferingPolicy`).
public enum StreamBufferingPolicy: Sendable, Hashable {
    /// Keep every element until consumed (default).
    case unbounded
    /// Keep at most `limit` elements, dropping the newest when full.
    case bufferingOldest(Int)
    /// Keep at most `limit` elements, dropping the oldest when full (ideal for "latest value wins" feeds).
    case bufferingNewest(Int)

    func asyncStreamPolicy<Element, Failure: Error>(_: Element.Type = Element.self, _: Failure.Type = Failure.self) -> AsyncThrowingStream<Element, Failure>.Continuation.BufferingPolicy {
        switch self {
        case .unbounded: return .unbounded
        case .bufferingOldest(let limit): return .bufferingOldest(limit)
        case .bufferingNewest(let limit): return .bufferingNewest(limit)
        }
    }

    func asyncStreamPolicy<Element>(_: Element.Type = Element.self) -> AsyncStream<Element>.Continuation.BufferingPolicy {
        switch self {
        case .unbounded: return .unbounded
        case .bufferingOldest(let limit): return .bufferingOldest(limit)
        case .bufferingNewest(let limit): return .bufferingNewest(limit)
        }
    }
}

/// Per-stream options for ``URLRequestClient/streamServerSentEvents(_:options:)``.
public struct ServerSentEventsOptions: Sendable {
    /// Resume from a previously received event id (sent as `Last-Event-ID` on the first connection).
    public var lastEventID: String?
    /// Deliver only events whose `event` field is in this set (`nil` = everything; events without a type match `"message"`).
    public var eventTypes: Set<String>?
    /// Overrides ``RequestClientConfigurator/streamReconnectPolicy``.
    public var reconnectPolicy: RetryPolicy?
    /// Overrides ``RequestClientConfigurator/serverSentEventsIdleTimeout``.
    public var idleTimeout: TimeInterval?
    /// Back-pressure strategy when the consumer is slower than the server.
    public var bufferingPolicy: StreamBufferingPolicy = .unbounded
    /// Reconnect (like a browser `EventSource`) when the server closes the stream cleanly instead of ending the
    /// sequence. Load balancers routinely cut idle streams; enable this for feeds that must stay alive.
    public var reconnectsOnServerClose = false

    public init(lastEventID: String? = nil,
                eventTypes: Set<String>? = nil,
                reconnectPolicy: RetryPolicy? = nil,
                idleTimeout: TimeInterval? = nil,
                bufferingPolicy: StreamBufferingPolicy = .unbounded,
                reconnectsOnServerClose: Bool = false) {
        self.lastEventID = lastEventID
        self.eventTypes = eventTypes
        self.reconnectPolicy = reconnectPolicy
        self.idleTimeout = idleTimeout
        self.bufferingPolicy = bufferingPolicy
        self.reconnectsOnServerClose = reconnectsOnServerClose
    }

    func accepts(_ event: ServerSentEvent) -> Bool {
        guard let eventTypes else { return true }
        return eventTypes.contains(event.event ?? "message")
    }
}

/// Incremental `text/event-stream` parser. Feed it bytes as they arrive; it returns complete events.
///
/// Field names are matched byte-wise and `data` lines are accumulated as bytes, so a line costs no allocation
/// until an event is dispatched.
public struct ServerSentEventParser: Sendable {
    private static let dataField: [UInt8] = Array("data".utf8)
    private static let eventField: [UInt8] = Array("event".utf8)
    private static let idField: [UInt8] = Array("id".utf8)
    private static let retryField: [UInt8] = Array("retry".utf8)

    private var line: [UInt8] = []
    private var dataBytes: [UInt8] = []
    private var hasData = false
    private var eventType: String?
    private var retry: Int?
    private var other: [String: String] = [:]
    private var hasFields = false
    private var previousWasCarriageReturn = false
    private var skippedBOM = false

    /// The last `id` received, to be sent as `Last-Event-ID` when reconnecting.
    public private(set) var lastEventID: String?

    public init(lastEventID: String? = nil) {
        self.lastEventID = lastEventID
        line.reserveCapacity(256)
        dataBytes.reserveCapacity(1024)
    }

    public mutating func feed(_ data: Data) -> [ServerSentEvent] {
        var events: [ServerSentEvent] = []
        data.withUnsafeBytes { buffer in
            feed(buffer, into: &events)
        }
        return events
    }

    public mutating func feed(_ bytes: some Sequence<UInt8>) -> [ServerSentEvent] {
        var events: [ServerSentEvent] = []
        feed(bytes, into: &events)
        return events
    }

    private mutating func feed(_ bytes: some Sequence<UInt8>, into events: inout [ServerSentEvent]) {
        for byte in bytes {
            switch byte {
            case 0x0D: // CR
                if let event = completeLine() { events.append(event) }
                previousWasCarriageReturn = true
            case 0x0A: // LF
                if previousWasCarriageReturn {
                    previousWasCarriageReturn = false
                } else if let event = completeLine() {
                    events.append(event)
                }
            default:
                previousWasCarriageReturn = false
                line.append(byte)
            }
        }
    }

    /// Call when the stream ends. Following the WHATWG specification an event that was cut before its terminating
    /// blank line is discarded, so this only resets the parser and never returns an event.
    @discardableResult
    public mutating func finish() -> ServerSentEvent? {
        line.removeAll(keepingCapacity: true)
        dataBytes.removeAll(keepingCapacity: true)
        hasData = false
        eventType = nil
        retry = nil
        other.removeAll()
        hasFields = false
        previousWasCarriageReturn = false
        return nil
    }

    private mutating func completeLine() -> ServerSentEvent? {
        defer { line.removeAll(keepingCapacity: true) }

        if !skippedBOM {
            skippedBOM = true
            if line.starts(with: [0xEF, 0xBB, 0xBF]) { line.removeFirst(3) }
        }

        if line.isEmpty {
            // Blank line: dispatch. Per specification an event without `data` is dropped (its `id`/`retry` still apply).
            guard hasFields else { return nil }
            if hasData { return dispatch() }
            resetPendingEvent()
            return nil
        }
        if line[0] == 0x3A { // ":" comment / keep-alive
            return nil
        }

        let fieldEnd = line.firstIndex(of: 0x3A) ?? line.endIndex
        let field = line[..<fieldEnd]
        var valueStart = fieldEnd
        if valueStart < line.endIndex { valueStart = line.index(after: valueStart) }
        if valueStart < line.endIndex, line[valueStart] == 0x20 { valueStart = line.index(after: valueStart) }
        let value = line[valueStart...]

        hasFields = true
        if field.elementsEqual(Self.dataField) {
            if hasData { dataBytes.append(0x0A) }
            dataBytes.append(contentsOf: value)
            hasData = true
        } else if field.elementsEqual(Self.eventField) {
            eventType = String(decoding: value, as: UTF8.self)
        } else if field.elementsEqual(Self.idField) {
            if !value.contains(0x00) { lastEventID = String(decoding: value, as: UTF8.self) }
        } else if field.elementsEqual(Self.retryField) {
            // ASCII digits only, as required by the specification (signs and other characters invalidate the field).
            if !value.isEmpty, value.allSatisfy({ (0x30...0x39).contains($0) }), let milliseconds = Int(String(decoding: value, as: UTF8.self)) {
                retry = milliseconds
            }
        } else {
            other[String(decoding: field, as: UTF8.self)] = String(decoding: value, as: UTF8.self)
        }
        return nil
    }

    private mutating func dispatch() -> ServerSentEvent {
        let event = ServerSentEvent(id: lastEventID,
                                    event: eventType,
                                    data: String(decoding: dataBytes, as: UTF8.self),
                                    retry: retry,
                                    other: other.isEmpty ? nil : other)
        resetPendingEvent()
        return event
    }

    private mutating func resetPendingEvent() {
        dataBytes.removeAll(keepingCapacity: true)
        hasData = false
        eventType = nil
        retry = nil
        other.removeAll()
        hasFields = false
    }
}
