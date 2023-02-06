//
//  NetworkExtensions.swift
//  NetworkManagerAsyncAwait
//
//  Created by Mapelli, Andrea Maria on 21/09/22.
//

import Foundation

extension HTTPURLResponse {
    func isResponseOK() -> Bool {
        return (200...299).contains(statusCode)
    }
    
    func isResponseInSequence(sequence: [Int]) -> Bool {
        return sequence.contains(statusCode)
    }
    
    func isUnauthorized() -> Bool {
        return statusCode == 401
    }
}

extension URLComponents {
    mutating func setQueryItems(with parameters: [String: String]) {
        self.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
    }
}

extension Dictionary {
    
    func logInfo() -> String {
        do {
            if JSONSerialization.isValidJSONObject(self), var dic = self as? [String:Any] {
                for key in (self as! [String:Any]).keys {
                    if key.hasPrefix("base64"), let _ = dic[key] as? String {
                        dic[key] = "Some data..."
                    }
                }
                let data = try JSONSerialization.data(withJSONObject: dic, options: .prettyPrinted)
                return String(data: data, encoding: .utf8) ?? "defaultvalue"
            }
            
        } catch _ {}
        
        return self.logInfoReadable()
    }
    
    private func logInfoReadable() -> String {
        var str = "\n"
        for (key, value) in self {
            str = str + "   \(key) : \(value);\n"
        }
        str.removeLast(1)
        return str
    }
}

extension Data {
    
    var rawResponse: String? {
        return self.toLogString
    }
    
    func toJSON(options: JSONSerialization.ReadingOptions = .allowFragments) -> Any? {
        return try? JSONSerialization.jsonObject(with: self, options: options)
    }
    
    func toString() -> String? {
        return String(data: self, encoding: .utf8)
    }
    
    var toLogString: String? {
        if let jsonString = toJSON() as? [String : Any] {
            return jsonString.logInfo()
        }
        return toString()
    }
}

// MARK: Localizable
protocol Localizable {
    var localized: String { get }
    
    func localizedFormat(withArguments args: CVarArg...) -> String
}

extension String: Localizable {
    var localized: String {
        return NSLocalizedString(self, comment: "")
    }

    func localizedFormat(withArguments args: CVarArg...) -> String {
        return String(format: self.localized, arguments: args)
    }
}
