import Darwin
import Foundation

/// The only kind of time that may consume a Commitment's remaining duration.
///
/// A Commitment consumes duration while macOS is *running*, including system
/// sleep, and not while the Mac is powered off (ADR 0015, stories 42–43). That
/// is a measurement, not a calendar calculation: the wall clock is settable by
/// any local administrator, so it can never be the source of this number.
///
/// Implementations report seconds since an arbitrary origin. The value only ever
/// moves forward within one origin, and the origin only changes when the counter
/// itself restarts — at boot. A reading that goes *backwards* is therefore
/// evidence of a power cycle, never of elapsed time, and
/// ``CommitmentClock`` charges nothing for it.
public protocol MonotonicTimeSource: Sendable {
    /// Seconds elapsed since this counter's origin. Advances while macOS runs,
    /// including while the system is asleep.
    var secondsSinceOrigin: TimeInterval { get }
}

/// The Darwin sleep-aware monotonic counter: `mach_continuous_time()`.
///
/// **Why this primitive, verified rather than assumed.** macOS offers two
/// families of monotonic counter, and only one of them counts system sleep. From
/// `man 3 clock_gettime`: `CLOCK_MONOTONIC` and `CLOCK_MONOTONIC_RAW` "will
/// continue to increment while the system is asleep", while `CLOCK_UPTIME_RAW`
/// "does not increment while the system is asleep" and is "identical to the
/// result of `mach_absolute_time()`". Measured on a development Mac five days
/// after boot, with the counters converted to seconds:
///
/// ```text
/// mach_absolute_time     175_397 s   ← awake only (== CLOCK_UPTIME_RAW)
/// mach_continuous_time   435_703 s   ← awake + asleep (== CLOCK_MONOTONIC_RAW)
/// wall clock since boot  435_696 s   ← agrees with the continuous counter
/// ```
///
/// So `mach_absolute_time()` / `CLOCK_UPTIME_RAW` would silently *pause* a
/// Commitment for every hour the lid was shut — story 42 says ordinary
/// lid-close behaviour must not pause a Commitment — and
/// `mach_continuous_time()` is the counter that matches "while macOS is
/// running, including sleep". `CLOCK_MONOTONIC_RAW` is the same counter through
/// the POSIX interface; the Mach call is used here because it needs no
/// `timespec` round trip and its name says what it does.
///
/// Both counters restart at boot, which is exactly the property that makes
/// powered-off time uncountable — and why restart recovery reads the durable
/// checkpoint instead (see ``CommitmentClock``).
public struct ContinuousMonotonicTimeSource: MonotonicTimeSource {
    /// Seconds per `mach_continuous_time()` tick on this machine.
    private static let secondsPerTick: Double = {
        var timebase = mach_timebase_info()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom != 0 else {
            // Apple Silicon and Intel both report a usable timebase; if the
            // kernel ever refuses, nanoseconds is the documented default ratio.
            return 1e-9
        }
        return Double(timebase.numer) / Double(timebase.denom) / 1e9
    }()

    public init() {}

    public var secondsSinceOrigin: TimeInterval {
        Double(mach_continuous_time()) * Self.secondsPerTick
    }
}
