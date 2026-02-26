//
//  Logger.swift
//  NetX
//
//  Created by Mapelli, Andrea Maria on 21/09/22.
//

import Foundation

final class Log {
    
    enum LogEvent: String {
        case error = "[❌ Error]" // error
        case info = "[ℹ️ Info]" // info
        case debug = "[🚀 Debug]" // debug
        case warning = "[⚠️ Warning]" // warning
    }
    
    static public func debug<T>(_ object: @autoclosure () -> T, filename: String = #file, line: Int = #line, function: String = #function) {
        printLog("\n\(LogEvent.debug.rawValue) ⏱ \(currentDateString()) 👉 \((filename as NSString).lastPathComponent) [\(line)]\n\(object())\n")
    }
    
    static public func info<T>(_ object: @autoclosure () -> T, filename: String = #file, line: Int = #line, function: String = #function) {
        printLog("\n\(LogEvent.info.rawValue) ⏱ \(currentDateString()) 👉 \((filename as NSString).lastPathComponent) [\(line)]\n\(object())\n")
    }
    
    static public func warning<T>(_ object: @autoclosure () -> T, filename: String = #file, line: Int = #line, function: String = #function) {
        printLog("\n\(LogEvent.warning.rawValue) ⏱ \(currentDateString()) 👉 \((filename as NSString).lastPathComponent) [\(line)]\n\(object())\n")
    }
    
    static public func error<T>(_ object: @autoclosure () -> T, filename: String = #file, line: Int = #line, function: String = #function) {
        printLog("\n\(LogEvent.error.rawValue) ⏱ \(currentDateString()) 👉 \((filename as NSString).lastPathComponent) [\(line)]\n\(object())\n")
    }
    
    
    static private var isLogEnabled: Bool {
        get {
            return true
        }
    }
    
    private static func printLog(_ text: String) {
        guard isLogEnabled else { return }
        print(text)
    }

    // MARK: - Thread Safe Date Formatter
    
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd-MM-yyyy HH:mm:ss.SSSS"
        return formatter
    }()
    
    private static let lock = NSLock()
    
    private static func currentDateString() -> String {
        lock.lock()
        defer { lock.unlock() }
        return dateFormatter.string(from: Date())
    }
}
