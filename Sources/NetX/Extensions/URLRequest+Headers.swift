//
//  URLRequest+Headers.swift
//  
//
//  Created by Franco Michele, IT on 13/01/23.
//

import Foundation

extension URLRequest {
    mutating func setHeaders(from router: APIConfiguration, isMultipartFormData: Bool, boundary: String? = nil) {
        router.commonHeaders?.forEach({ (key, value) in
            setValue(value, forHTTPHeaderField: key)
        })
        
        router.customHeaders?.forEach { (field, value) in
            setValue(value, forHTTPHeaderField: field)
        }
        
        if isMultipartFormData {
            guard let boundary else { return }
            let customMultiformDataHeader: [String: String] = [
                HTTPHeaderField.contentType.rawValue: "multipart/form-data; boundary=\(boundary)"
            ]
            customMultiformDataHeader.forEach({ (key, value) in
                setValue(value, forHTTPHeaderField: key)
            })
        }
    }
}

extension URLRequest {
    /// Set a multipart/form-data HTTP body from a `MultipartFormData` instance
    /// - Parameters:
    ///   - formData: The `MultipartFormData` instance containing fields and files.
    ///   - boundary: The multipart boundary string.
    mutating func setMultipartFormDataBody(formData: MultipartFormData, boundary: String) {
        var body = Data()
        let lineBreak = "\r\n"
        
        // Add text fields
        for field in formData.fields {
            body.append("--\(boundary)\(lineBreak)")
            body.append("Content-Disposition: form-data; name=\"\(field.key)\"\(lineBreak + lineBreak)")
            body.append("\(field.value)\(lineBreak)")
        }
        
        // Add file fields
        for file in formData.files {
            body.append("--\(boundary)\(lineBreak)")
            body.append("Content-Disposition: form-data; name=\"\(file.key)\"; filename=\"\(file.fileName)\"\(lineBreak)")
            body.append("Content-Type: \(guessMimeType(for: file.fileName))\(lineBreak + lineBreak)")
            body.append(file.data)
            body.append(lineBreak)
        }
        
        // Final boundary
        body.append("--\(boundary)--\(lineBreak)")
        
        self.httpBody = body
        self.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    }
    
    /// Guess MIME type based on file extension (fallback to "application/octet-stream")
    private func guessMimeType(for filename: String) -> String {
        if filename.hasSuffix(".jpeg") || filename.hasSuffix(".jpg") {
            return "image/jpeg"
        } else if filename.hasSuffix(".png") {
            return "image/png"
        } else if filename.hasSuffix(".json") {
            return "application/json"
        } else if filename.hasSuffix(".pdf") {
            return "application/pdf"
        }
        return "application/octet-stream"
    }
}
