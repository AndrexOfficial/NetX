//
//  JSONModelCreator.swift
//  NetworkManagerAsyncAwaitTests
//
//  Created by Mapelli, Andrea Maria on 29/09/22.
//

import Foundation

class JSONModelCreator {
    /// Creates a JSON from a given Encodable model
    static func createJSON<J: Encodable>(_ jsonInfo: J) -> Data? {
        let encoder = JSONEncoder()
        if let jsonData = try? encoder.encode(jsonInfo) {
            return jsonData
        }
        return nil
    }
}
