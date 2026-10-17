//
//  ResponseDecoder.swift
//  NetX
//

import Foundation

/// Use as the generic type of a request whose body you do not care about (e.g. `204 No Content`).
public struct EmptyResponse: Codable, Sendable, Hashable {
    public init() {}
}

/// Decodes response bodies, with special handling for raw `Data`, `String`, ``EmptyResponse`` and empty bodies.
struct ResponseDecoder: Sendable {
    private let box: DecoderBox

    init(decoder: JSONDecoder) {
        box = DecoderBox(decoder)
    }

    init(box: DecoderBox) {
        self.box = box
    }

    var decoder: JSONDecoder { box.decoder }

    func decode<T: Decodable>(_ type: T.Type, from data: Data, statusCode: Int) throws(NetXError) -> T {
        if T.self == Data.self || T.self == Data?.self, let value = data as? T {
            return value
        }
        if T.self == String.self || T.self == String?.self,
           let value = (String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)) as? T {
            return value
        }
        if T.self == EmptyResponse.self || T.self == EmptyResponse?.self, let value = EmptyResponse() as? T {
            return value
        }

        if data.isEmpty {
            if let optionalType = T.self as? any ExpressibleByNilLiteral.Type, let value = optionalType.init(nilLiteral: ()) as? T {
                return value
            }
            // 0.1.x behaviour: an empty payload is treated as an empty JSON object.
            do {
                return try box.decoder.decode(T.self, from: Data("{}".utf8))
            } catch {
                throw .networkFailed(reason: .missingData)
            }
        }

        do {
            return try box.decoder.decode(T.self, from: data)
        } catch {
            throw .networkFailed(reason: .jsonParsingError(error))
        }
    }
}

public extension JSONDecoder {
    /// Decoder used by NetX by default: lenient ISO-8601 dates (with or without fractional seconds and offsets),
    /// date-only strings and epoch timestamps (seconds or milliseconds).
    static func netxDefault() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .netxFlexible
        return decoder
    }
}

public extension JSONEncoder {
    /// Encoder used by NetX by default: ISO-8601 dates.
    static func netxDefault() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

public extension JSONDecoder.DateDecodingStrategy {
    /// Accepts ISO-8601 strings (`2024-01-31T10:20:30Z`, `2024-01-31T10:20:30.123+01:00`, `2024-01-31`)
    /// and numeric epochs (seconds, or milliseconds when > 10^12).
    static var netxFlexible: JSONDecoder.DateDecodingStrategy {
        .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Double.self) {
                return number > 1_000_000_000_000 ? Date(timeIntervalSince1970: number / 1000) : Date(timeIntervalSince1970: number)
            }
            let string = try container.decode(String.self)
            if let date = FlexibleDateParser.parse(string) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unrecognized date format: \(string)")
        }
    }
}

/// ISO-8601 parsing. iOS 15+ uses `Date.ISO8601FormatStyle` (Foundation's `FormatStyle`/`ParseStrategy` API);
/// earlier systems fall back to `ISO8601DateFormatter` / `DateFormatter`.
public enum FlexibleDateParser {

    public static func parse(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if #available(iOS 15, *) {
            if let date = try? Date(trimmed, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)) { return date }
            if let date = try? Date(trimmed, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon)) { return date }
            if let date = try? Date(trimmed, strategy: .iso8601) { return date }
            if let date = try? Date(trimmed, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .colon)) { return date }
            if let date = try? Date(trimmed, strategy: .iso8601.year().month().day().dateSeparator(.dash)) { return date }
            if let date = try? Date(trimmed, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) { return date }
            if let date = try? Date(trimmed, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: false)) { return date }
            return nil
        }

        if let date = legacyFractional.date(from: trimmed) { return date }
        if let date = legacyStandard.date(from: trimmed) { return date }
        if let date = legacyDateOnly.date(from: trimmed) { return date }
        if let date = legacyNoZone.date(from: trimmed) { return date }
        return nil
    }

    // Formatters are immutable after creation; parsing is thread-safe.
    nonisolated(unsafe) private static let legacyFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static let legacyStandard: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let legacyDateOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let legacyNoZone: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
        return formatter
    }()
}

extension DateFormatter {
    /// Formatter used by NetX 0.1.x (`yyyy-MM-dd'T'HH:mm:ss.SSSZ`). Kept for compatibility.
    static let iso8601Full: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}
