import Foundation
import RetreatCore
import RetreatIPC

/// What happened to one thing the uninstaller was asked to take off this Mac.
public struct UninstallStepResult: Hashable, Sendable {
    public enum Outcome: Hashable, Sendable {
        /// It was there, and it is gone.
        case removed

        /// It was not there to begin with — an ordinary result, not a failure.
        /// A Mac that used the supported in-app uninstall has already had its
        /// launchd job unregistered by then, and a Mac that never ran the
        /// development loop never had one.
        case notPresent

        /// It is still there. The reason is kept verbatim so the report can say
        /// something true rather than "uninstall failed".
        case failed(reason: String)
    }

    /// What was being removed, as a path or a launchd label.
    public let item: String
    public let outcome: Outcome

    public init(item: String, outcome: Outcome) {
        self.item = item
        self.outcome = outcome
    }

    public var isFailure: Bool {
        if case .failed = outcome { return true }
        return false
    }
}

/// The privileged uninstaller's whole answer.
public struct UninstallReport: Hashable, Sendable {
    /// Why nothing was removed, or `nil` when the uninstall was permitted.
    public let refusal: UninstallRefusalCause?

    public let steps: [UninstallStepResult]

    public init(refusal: UninstallRefusalCause?, steps: [UninstallStepResult]) {
        self.refusal = refusal
        self.steps = steps
    }

    public var wasRefused: Bool { refusal != nil }

    /// Whether every privileged item is off this Mac.
    public var isComplete: Bool { refusal == nil && !steps.contains(where: \.isFailure) }

    /// The shell answer, so a checklist step can be scripted: `0` done, `3`
    /// refused, `4` permitted but something could not be removed.
    public var exitCode: Int32 {
        if wasRefused { return 3 }
        return isComplete ? 0 : 4
    }
}

/// Takes a running launchd job out of the system domain.
///
/// A seam because it is a process spawn: `launchctl` is the supported way to
/// stop a system daemon, and a spawn is not something a test can observe
/// without one.
public protocol PrivilegedJobUnloading: Sendable {
    /// - Returns: `nil` when the job is gone (including when it was never
    ///   loaded), or a reason it could not be.
    func unload(label: String) -> String?
}

/// The privileged half of the supported uninstall (ADR 0001, story 61).
///
/// This is where the refusal is *enforced*, as opposed to displayed. It runs as
/// root, out of `RetreatDaemon --uninstall`, and it asks
/// ``UninstallGate`` before it touches anything. A person who never opens
/// Retreat's user interface — who finds the uninstaller and runs it directly
/// during a Commitment — is refused here, by the same component that holds the
/// Commitment, over state only root can read.
///
/// **What it deliberately cannot do.** It does not deactivate the system
/// extension and does not unregister the launchd job with `SMAppService`:
/// macOS only accepts either from the app bundle that owns them, so those are
/// the app's steps (`UninstallCoordinator`). It removes what only root can
/// remove — the daemon's durable Commitment records, the enforcement directive,
/// and any job the development loop hand-installed — and it stops the running
/// daemon so nothing is rewriting the directory as it empties.
public struct PrivilegedUninstall: Sendable {
    /// Everything root-owned that Retreat puts on a Mac.
    public struct Locations: Hashable, Sendable {
        /// `/Library/Application Support/Retreat` — the checkpoints and the
        /// enforcement directive (ADR 0011: nothing else is ever written here).
        public let stateDirectory: URL

        /// The launchd property list `Scripts/dev-daemon.sh` installs. The
        /// supported install has no file here: `SMAppService` keeps its
        /// registration inside the app bundle.
        public let developmentLaunchDaemonPlist: URL

        /// The daemon `Scripts/dev-daemon.sh` installs. Since issue #82 the
        /// daemon travels as an app-like wrapper bundle — the structure that can
        /// embed the provisioning profile authorizing its restricted entitlement
        /// — so the dev loop installs a `.app`, not a bare executable.
        public let developmentHelperBundle: URL

        /// The bare executable the dev loop installed before issue #82. Still
        /// removed, because a Mac that ran the old loop still has it, and a
        /// leftover root-owned copy of the daemon is exactly what ADR 0001's
        /// "nothing of Retreat's is left running" claim must not gloss over.
        public let legacyDevelopmentHelperBinary: URL

        public init(
            stateDirectory: URL,
            developmentLaunchDaemonPlist: URL,
            developmentHelperBundle: URL,
            legacyDevelopmentHelperBinary: URL
        ) {
            self.stateDirectory = stateDirectory
            self.developmentLaunchDaemonPlist = developmentLaunchDaemonPlist
            self.developmentHelperBundle = developmentHelperBundle
            self.legacyDevelopmentHelperBinary = legacyDevelopmentHelperBinary
        }

        public static let production = Locations(
            stateDirectory: FileCommitmentCheckpointStore.defaultDirectory,
            developmentLaunchDaemonPlist: URL(
                fileURLWithPath:
                    "/Library/LaunchDaemons/\(RetreatDaemonService.launchDaemonLabel).plist"
            ),
            developmentHelperBundle: URL(
                fileURLWithPath:
                    "/Library/PrivilegedHelperTools/\(RetreatDaemonService.launchDaemonLabel).app"
            ),
            legacyDevelopmentHelperBinary: URL(
                fileURLWithPath:
                    "/Library/PrivilegedHelperTools/\(RetreatDaemonService.launchDaemonLabel)"
            )
        )
    }

    let locations: Locations
    let jobs: any PrivilegedJobUnloading

    public init(
        locations: Locations = .production,
        jobs: any PrivilegedJobUnloading = LaunchctlJobUnloader()
    ) {
        self.locations = locations
        self.jobs = jobs
    }

    /// Removes the privileged pieces, or refuses.
    ///
    /// - Parameter ruling: the answer ``UninstallGate`` gave for the state the
    ///   caller could see. Passed in rather than fetched here so the *source*
    ///   of the state — a live daemon over XPC, or the durable record when the
    ///   daemon is not running — is decided in one place and this stays
    ///   testable without either.
    public func perform(
        given ruling: UninstallRuling, reservationID: UUID? = nil
    ) -> UninstallReport {
        if case .refused(let cause) = ruling {
            // Nothing has been touched, and the report says which of the two
            // refusals it was so the caller can print something true.
            return UninstallReport(refusal: cause, steps: [])
        }

        let store = DurableCommitmentStore.file(directory: locations.stateDirectory)
        if case .refused(let reason) = Self.rulingFromDurableState(
            store, reservationID: reservationID)
        {
            return UninstallReport(refusal: reason, steps: [])
        }
        var steps: [UninstallStepResult] = []

        // Stopped first, so the daemon is not rewriting the checkpoint as the
        // directory is emptied. A daemon that has already been unregistered by
        // the app is simply not loaded, which is a `notPresent`, not a failure.
        let label = RetreatDaemonService.launchDaemonLabel
        if let reason = jobs.unload(label: label) {
            steps.append(UninstallStepResult(item: label, outcome: .failed(reason: reason)))
            return UninstallReport(refusal: nil, steps: steps)
        } else {
            steps.append(UninstallStepResult(item: label, outcome: .removed))
        }

        // A queued activation can reach a temporarily unresponsive daemon
        // between an offline read and bootout. Never erase a newer decision.
        if case .refused(let reason) = Self.rulingFromDurableState(
            store, reservationID: reservationID)
        {
            return UninstallReport(refusal: reason, steps: steps)
        }

        for url in [
            locations.stateDirectory,
            locations.developmentLaunchDaemonPlist,
            locations.developmentHelperBundle,
            locations.legacyDevelopmentHelperBinary,
        ] {
            let step = remove(url)
            steps.append(step)
            if step.isFailure { break }
        }

        return UninstallReport(refusal: nil, steps: steps)
    }

    /// An unresponsive Mach service does not establish idle. Both records
    /// must agree, including the exclusive maintenance reservation. A deadline
    /// can establish expiry only within its own identified boot session.
    public static func rulingFromDurableState(
        _ store: DurableCommitmentStore = .file(),
        asOf now: Date = Date(),
        reservationID: UUID? = nil,
        continuousSeconds: TimeInterval = BootClock.continuousSeconds,
        bootID: String? = BootClock.bootID
    ) -> UninstallRuling {
        let recovery = store.recover()
        guard recovery.isSound else { return .refused(.enforcementStateUnknown) }
        guard let checkpoint = recovery.checkpoint else { return .mayUninstall }
        if let lease = checkpoint.reservation, lease.id != reservationID,
            lease.isLive(at: continuousSeconds, bootID: bootID)
        {
            return .refused(.enforcementStateUnknown)
        }
        guard let active = checkpoint.state.activeCommitment else { return .mayUninstall }
        var remaining = active.remainingDuration
        if let anchor = checkpoint.anchor, let bootID, anchor.bootID == bootID,
            anchor.continuousSeconds <= continuousSeconds
        {
            remaining = anchor.deadline - continuousSeconds
        }
        guard remaining > 0 else { return .mayUninstall }
        return .refused(
            .commitmentActive(
                endsAt: ProjectedEndTime(projectingFrom: now, remainingDuration: remaining)))
    }

    private func remove(_ url: URL) -> UninstallStepResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return UninstallStepResult(item: url.path, outcome: .notPresent)
        }
        do {
            try FileManager.default.removeItem(at: url)
            return UninstallStepResult(item: url.path, outcome: .removed)
        } catch {
            return UninstallStepResult(
                item: url.path,
                outcome: .failed(reason: (error as NSError).localizedDescription)
            )
        }
    }
}

/// `launchctl bootout system/<label>`.
public struct LaunchctlJobUnloader: PrivilegedJobUnloading {
    public init() {}

    public func unload(label: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "system/\(label)"]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()

        do {
            try process.run()
        } catch {
            return (error as NSError).localizedDescription
        }
        process.waitUntilExit()

        // 3 is `launchctl`'s "no such process" — the job was not loaded, which
        // is the ordinary result after the app has unregistered it.
        if process.terminationStatus == 0 || process.terminationStatus == 3 { return nil }

        let detail = String(
            decoding: (try? errors.fileHandleForReading.readToEnd()) ?? Data(),
            as: UTF8.self
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty
            ? "launchctl bootout exited \(process.terminationStatus)"
            : detail
    }
}
