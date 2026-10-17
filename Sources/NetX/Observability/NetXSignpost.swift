//
//  NetXSignpost.swift
//  NetX
//

import Foundation
import os

/// `OSSignposter` intervals (iOS 15+): every request appears in Instruments' Points of Interest track
/// with its real duration. No-op on earlier systems.
enum NetXSignpost {

    final class Interval: @unchecked Sendable {
        fileprivate let name: StaticString
        fileprivate let state: AnyObject?

        fileprivate init(name: StaticString, state: AnyObject?) {
            self.name = name
            self.state = state
        }
    }

    @available(iOS 15, *)
    private enum Modern {
        static let signposter = OSSignposter(subsystem: NetX.subsystem, category: .pointsOfInterest)
    }

    static func begin(_ name: StaticString, _ message: String) -> Interval {
        if #available(iOS 15, *) {
            let signposter = Modern.signposter
            guard signposter.isEnabled else { return Interval(name: name, state: nil) }
            let state = signposter.beginInterval(name, id: signposter.makeSignpostID(), "\(message, privacy: .public)")
            return Interval(name: name, state: state)
        }
        return Interval(name: name, state: nil)
    }

    static func end(_ interval: Interval, _ message: String = "") {
        if #available(iOS 15, *), let state = interval.state as? OSSignpostIntervalState {
            Modern.signposter.endInterval(interval.name, state, "\(message, privacy: .public)")
        }
    }
}
