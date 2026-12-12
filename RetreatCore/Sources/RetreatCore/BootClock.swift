import Darwin
import Foundation

/// Sleep-inclusive time shared by the daemon and the provider. Counter values
/// are comparable across processes only within one identified boot session.
public enum BootClock {
    public static let bootID: String? = {
        var buffer = [CChar](repeating: 0, count: 64)
        var size = buffer.count
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0,
            size > 1, size <= buffer.count
        else { return nil }
        return UUID(
            uuidString: String(
                decoding: buffer.prefix(size - 1).map(UInt8.init(bitPattern:)), as: UTF8.self))?
            .uuidString
    }()

    private static let secondsPerTick: Double = {
        var timebase = mach_timebase_info()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom != 0 else {
            return 1e-9
        }
        return Double(timebase.numer) / Double(timebase.denom) / 1e9
    }()

    public static var continuousSeconds: TimeInterval {
        Double(mach_continuous_time()) * secondsPerTick
    }
}
