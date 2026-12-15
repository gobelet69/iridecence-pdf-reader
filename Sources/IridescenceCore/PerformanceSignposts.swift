import Foundation
import os

/// Lightweight `OSSignposter` instrumentation for UI frame pacing, navigation,
/// indexing, search, and OCR profiling with zero overhead when not captured.
public enum PerformanceSignposts {
    public static let signposter = OSSignposter(
        subsystem: "com.111iridescence.pdfreader",
        category: "Performance"
    )

    @inline(__always)
    public static func begin(_ name: StaticString) -> OSSignpostIntervalState {
        let id = signposter.makeSignpostID()
        return signposter.beginInterval(name, id: id)
    }

    @inline(__always)
    public static func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
        signposter.endInterval(name, state)
    }

    @inline(__always)
    public static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let state = begin(name)
        defer { end(name, state) }
        return try body()
    }
}
