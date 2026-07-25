import Foundation

/// The one encoding used on the daemon's XPC surface.
///
/// Requests, statuses, and errors travel as JSON `Data` so both ends share the
/// canonical `RetreatCore` value types rather than a parallel set of
/// `NSSecureCoding` classes. Both ends must use this type — a mismatched coder
/// is a protocol change.
///
/// Coders are created per call: these are low-rate control-plane messages, not
/// the filter's per-flow hot path, so a shared mutable coder would buy nothing
/// and cost concurrency safety.
public enum DaemonWireCoding {
    public static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        try JSONEncoder().encode(value)
    }

    public static func decode<Value: Decodable>(
        _ type: Value.Type,
        from data: Data
    ) throws -> Value {
        try JSONDecoder().decode(type, from: data)
    }
}
