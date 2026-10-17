//
//  Data+MIMEType.swift
//  NetX
//
//  Created by Mapelli, Andrea Maria on 01/12/22.
//

import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

extension Data {

    /// MIME type inferred from the leading "magic bytes" of the payload.
    public var sniffedMIMEType: String? {
        guard count >= 4 else { return nil }
        let bytes = [UInt8](prefix(12))

        switch (bytes[0], bytes[1], bytes[2], bytes[3]) {
        case (0xFF, 0xD8, _, _):
            return "image/jpeg"
        case (0x89, 0x50, 0x4E, 0x47):
            return "image/png"
        case (0x47, 0x49, 0x46, 0x38):
            return "image/gif"
        case (0x49, 0x49, 0x2A, 0x00), (0x4D, 0x4D, 0x00, 0x2A):
            return "image/tiff"
        case (0x25, 0x50, 0x44, 0x46):
            return "application/pdf"
        case (0x50, 0x4B, 0x03, 0x04), (0x50, 0x4B, 0x05, 0x06):
            return "application/zip"
        case (0x1F, 0x8B, _, _):
            return "application/gzip"
        case (0x52, 0x49, 0x46, 0x46) where bytes.count >= 12 && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50:
            return "image/webp"
        default:
            return nil
        }
    }

    var mimeType: String? { sniffedMIMEType }

    mutating func append(_ string: String) {
        append(contentsOf: Array(string.utf8))
    }
}

/// MIME type helpers.
public enum MIMEType {
    public static let octetStream = "application/octet-stream"
    public static let json = "application/json"

    /// Resolves the MIME type of a file from its extension.
    ///
    /// On iOS 14+ it relies on `UniformTypeIdentifiers` (`UTType`), which knows every system registered type;
    /// older systems use a built-in table of common formats.
    public static func resolve(fileName: String) -> String? {
        let ext = (fileName as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }

        if #available(iOS 14, *) {
            if let type = UTType(filenameExtension: ext), let mime = type.preferredMIMEType {
                return mime
            }
        }
        return fallbackTable[ext]
    }

    private static let fallbackTable: [String: String] = [
        "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif", "webp": "image/webp",
        "heic": "image/heic", "svg": "image/svg+xml", "pdf": "application/pdf", "json": "application/json",
        "txt": "text/plain", "csv": "text/csv", "xml": "application/xml", "zip": "application/zip",
        "gz": "application/gzip", "mp4": "video/mp4", "mov": "video/quicktime", "mp3": "audio/mpeg",
        "m4a": "audio/mp4", "wav": "audio/wav", "html": "text/html"
    ]
}
