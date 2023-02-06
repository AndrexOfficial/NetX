//
//  URLRequest+Headers.swift
//  
//
//  Created by Franco Michele, IT on 13/01/23.
//

import Foundation

extension URLRequest {
    mutating func setHeaders(from router: APIConfiguration, isImageUpload: Bool, boundary: String? = nil) {
        router.commonHeaders?.forEach({ (key, value) in
            setValue(value, forHTTPHeaderField: key)
        })
        
        router.customHeaders?.forEach { (field, value) in
            setValue(value, forHTTPHeaderField: field)
        }
        
        if isImageUpload {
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
    /// [Key: (Data, filename)]
    mutating func setMultipartFormDataBody(params: [String: (Data, filename: String?)], boundary: String, mimeType: String) {
        var body = Data()
        let lineBreak = "\r\n"
        /// key == fieldName
        for (key, (data, filename)) in params {
            body.append("--\(boundary)\(lineBreak)")
            
            if let filename = filename {
                body.append("Content-Disposition: form-data; name=\"\(key)\"; filename=\"\(filename)\"\(lineBreak)")
            } else {
                body.append("Content-Disposition: form-data; name=\"\(key)\"\(lineBreak)")
            }
            body.append("Content-Type: \(mimeType + lineBreak + lineBreak)")
            body.append(data)
        }
        
        body.append("\(lineBreak)--\(boundary)--\(lineBreak)")
        httpBody = body
    }
}
