//
//  File.swift
//  NetX
//
//  Created by Andrea Mapelli on 01/12/2024.
//

import Foundation

public struct MultipartFormData {
    /// Represents a single form-data text field
    public struct Field {
        let key: String
        let value: String
    }
    
    /// Represents a single form-data file field
    public struct File {
        let key: String
        let data: Data
        let fileName: String
        let mimeType: String
    }
    
    /// Array of text fields
    private(set) var fields: [Field] = []
    
    /// Array of file fields
    private(set) var files: [File] = []
    
    /// Public initializer
    public init() {}
    
    /// Add a text field to the form-data
    mutating public func addField(key: String, value: String) {
        fields.append(Field(key: key, value: value))
    }
    
    /// Add a file field to the form-data
    mutating public func addFile(key: String, data: Data, fileName: String, mimeType: String = "application/octet-stream") {
        files.append(File(key: key, data: data, fileName: fileName, mimeType: mimeType))
    }
}
