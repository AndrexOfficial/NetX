//
//  MultipartFormData.swift
//  NetX
//
//  Created by Andrea Mapelli on 01/12/2024.
//

import Foundation

/// A `multipart/form-data` body made of text fields and file parts.
public struct MultipartFormData: Sendable, Hashable {

    /// Represents a single form-data text field.
    public struct Field: Sendable, Hashable {
        public let key: String
        public let value: String

        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }
    }

    /// Represents a single form-data file field.
    public struct File: Sendable, Hashable {
        public let key: String
        public let data: Data
        public let fileName: String
        public let mimeType: String

        public init(key: String, data: Data, fileName: String, mimeType: String = MIMEType.octetStream) {
            self.key = key
            self.data = data
            self.fileName = fileName
            self.mimeType = mimeType
        }

        /// The MIME type that is actually written to the body: the explicit type when provided,
        /// otherwise a type resolved from the file extension or sniffed from the data.
        public var resolvedMIMEType: String {
            guard mimeType.isEmpty || mimeType == MIMEType.octetStream else { return mimeType }
            return MIMEType.resolve(fileName: fileName) ?? data.sniffedMIMEType ?? MIMEType.octetStream
        }
    }

    /// Text fields, in insertion order.
    public private(set) var fields: [Field] = []

    /// File parts, in insertion order.
    public private(set) var files: [File] = []

    public init() {}

    public init(fields: [Field], files: [File] = []) {
        self.fields = fields
        self.files = files
    }

    /// Adds a text field to the form-data.
    public mutating func addField(key: String, value: String) {
        fields.append(Field(key: key, value: value))
    }

    /// Adds a file part to the form-data.
    public mutating func addFile(key: String, data: Data, fileName: String, mimeType: String = MIMEType.octetStream) {
        files.append(File(key: key, data: data, fileName: fileName, mimeType: mimeType))
    }

    public var isEmpty: Bool { fields.isEmpty && files.isEmpty }

    /// Sum of all file sizes, in bytes.
    public var totalFileSize: Int { files.reduce(0) { $0 + $1.data.count } }

    /// Creates a boundary that is extremely unlikely to collide with the payload.
    public static func makeBoundary() -> String {
        "NetX-\(UUID().uuidString)"
    }

    /// `Content-Type` header value for the given boundary.
    public func contentType(boundary: String) -> String {
        "multipart/form-data; boundary=\(boundary)"
    }

    /// Serializes fields and files following RFC 7578.
    public func encodedBody(boundary: String) -> Data {
        let lineBreak = "\r\n"
        var body = Data()
        body.reserveCapacity(totalFileSize + 512 * (fields.count + files.count))

        for field in fields {
            body.append("--\(boundary)\(lineBreak)")
            body.append("Content-Disposition: form-data; name=\"\(Self.escape(field.key))\"\(lineBreak)\(lineBreak)")
            body.append("\(field.value)\(lineBreak)")
        }

        for file in files {
            body.append("--\(boundary)\(lineBreak)")
            body.append("Content-Disposition: form-data; name=\"\(Self.escape(file.key))\"; filename=\"\(Self.escape(file.fileName))\"\(lineBreak)")
            body.append("Content-Type: \(file.resolvedMIMEType)\(lineBreak)\(lineBreak)")
            body.append(file.data)
            body.append(lineBreak)
        }

        body.append("--\(boundary)--\(lineBreak)")
        return body
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }
}
