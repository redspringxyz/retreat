import Foundation
import SystemExtensions
import os

/// How far the RetreatFilter system extension has got towards being installed
/// and activated.
///
/// The *presentation* of these states — the live checklist, the "Open System
/// Settings" deep link, the denied/stuck recovery panel — belongs to onboarding
/// (``PrivilegedComponentApproval``, ticket 0012), which reads them through
/// ``observe(_:)``. This type supplies the state and the request, so the flow
/// renders something truthful rather than inventing it.
enum SystemExtensionActivationState: Hashable, Sendable {
    /// Nothing has been asked for yet.
    case notRequested

    /// The request is with the system.
    case requesting

    /// macOS is waiting for a human to approve the extension in System
    /// Settings. Nothing Retreat can do moves this on; only a person can.
    case awaitingApproval

    /// Installed and running. Enforcement is possible — though whether it
    /// actually *works* is a separate question that only the end-to-end
    /// validation of ticket 0007 can answer (ADR 0014, stories 25–28).
    case installed

    /// Installed, but the replacement takes effect on the next restart.
    case installsAfterRestart

    case blocked(SystemExtensionActivationBlocker)

    /// Whether Retreat is still waiting on something rather than done or
    /// stuck. Useful to 0012's checklist; deliberately not called "ready",
    /// because an installed extension is not by itself proof of enforcement.
    nonisolated var isSettled: Bool {
        switch self {
        case .installed, .installsAfterRestart, .blocked: true
        case .notRequested, .requesting, .awaitingApproval: false
        }
    }
}

/// What is standing between Retreat and an installed extension, in terms a
/// person can be told about.
enum SystemExtensionActivationBlocker: Hashable, Sendable {
    /// The approval was refused, or the extension is not authorized. The only
    /// recovery is a trip to System Settings, so this must never be presented
    /// as something Retreat can retry its way out of.
    case approvalRefused

    /// Another request replaced this one — ordinary when activation is
    /// requested twice, and not worth telling anyone about.
    case superseded

    /// The extension is not where macOS requires it to be. In practice this is
    /// an app that has not been moved to /Applications.
    case appNotInApplications

    /// Anything else, kept as its raw code so a diagnostic can be specific
    /// without this enum having to enumerate every `OSSystemExtensionError`.
    case other(code: Int)

    nonisolated static func classifying(_ error: any Error) -> SystemExtensionActivationBlocker {
        let code = (error as NSError).code
        guard (error as NSError).domain == OSSystemExtensionErrorDomain,
            let known = OSSystemExtensionError.Code(rawValue: code)
        else {
            return .other(code: code)
        }
        switch known {
        case .authorizationRequired: return .approvalRefused
        case .requestSuperseded: return .superseded
        case .extensionNotFound, .unsupportedParentBundleLocation: return .appNotInApplications
        default: return .other(code: code)
        }
    }
}

/// Asks macOS to install and activate the RetreatFilter system extension.
///
/// The approval user interface is *not* here — macOS owns it, and 0012 owns
/// guiding the person to it. This type only submits the request and reports
/// what came back.
///
/// **Not covered by an automated test above the state mapping.** A system
/// extension cannot be installed by a test: it needs a Developer ID signature,
/// a provisioning profile carrying the Network Extension capability, the app to
/// be in `/Applications`, and a human at System Settings. The mapping from
/// results and errors to ``SystemExtensionActivationState`` *is* tested,
/// because that is the part that decides what a person gets told.
final class SystemExtensionActivator: NSObject, OSSystemExtensionRequestDelegate,
    @unchecked Sendable
{
    /// The RetreatFilter bundle identifier, as embedded in the app. Must match
    /// the RetreatFilter target's `PRODUCT_BUNDLE_IDENTIFIER` and
    /// `NEFilterManagerConfiguration.providerBundleIdentifier`, which the
    /// daemon names when it arms the filter.
    nonisolated static let providerBundleIdentifier = "com.redspring.Retreat.filter"

    private let bundleIdentifier: String
    private let queue: DispatchQueue
    private let log = Logger(subsystem: "com.redspring.Retreat", category: "systemextension")

    private let lock = NSLock()
    private nonisolated(unsafe) var storedState: SystemExtensionActivationState = .notRequested
    private nonisolated(unsafe) var observers:
        [@Sendable (SystemExtensionActivationState) -> Void] = []

    nonisolated init(
        bundleIdentifier: String = SystemExtensionActivator.providerBundleIdentifier,
        queue: DispatchQueue = DispatchQueue(label: "com.redspring.Retreat.systemextension")
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.queue = queue
    }

    nonisolated var state: SystemExtensionActivationState {
        lock.withLock { storedState }
    }

    /// Adds an observer of activation-state changes, called immediately with
    /// the current state.
    nonisolated func observe(
        _ observer: @escaping @Sendable (SystemExtensionActivationState) -> Void
    ) {
        let current = lock.withLock { () -> SystemExtensionActivationState in
            observers.append(observer)
            return storedState
        }
        observer(current)
    }

    /// Whether macOS will even consider a system-extension request from an app
    /// at this location.
    ///
    /// `OSSystemExtensionManager` refuses an app outside `/Applications`, and
    /// Retreat is a direct download that lands in `~/Downloads` (ADR 0008), so
    /// this is an ordinary first-run state rather than an error. Asking anyway
    /// would produce an approval prompt that cannot succeed, which is a poor
    /// thing to show someone before onboarding has explained anything.
    nonisolated static func supportsActivation(fromBundleAt url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix("/Applications/")
    }

    /// Submits an activation request if this copy of Retreat is somewhere
    /// macOS can install a system extension from.
    ///
    /// - Returns: whether a request was submitted.
    @discardableResult
    nonisolated func activateIfSupported(bundleURL: URL = Bundle.main.bundleURL) -> Bool {
        guard Self.supportsActivation(fromBundleAt: bundleURL) else {
            transition(to: .blocked(.appNotInApplications))
            return false
        }
        activate()
        return true
    }

    /// Submits an activation request.
    ///
    /// Safe to call every launch: macOS treats a request for an already-active
    /// extension of the same version as a no-op, and ADR 0014 wants the filter
    /// installed and authorized at all times, with only its *configuration*
    /// armed and disarmed.
    nonisolated func activate() {
        transition(to: .requesting)
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: bundleIdentifier,
            queue: queue
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    // MARK: - OSSystemExtensionRequestDelegate

    nonisolated func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension replacement: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        // Always replace. An installed extension that does not match the app
        // beside it is the shape of a stale or tampered enforcement component,
        // and refusing the replacement would leave it in place. Refusing to
        // *install* an update during an active Commitment is a different
        // question, owned by ADR 0016 and ticket 0015.
        .replace
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        transition(to: .awaitingApproval)
    }

    nonisolated func request(
        _ request: OSSystemExtensionRequest,
        didFinishWithResult result: OSSystemExtensionRequest.Result
    ) {
        transition(to: result == .willCompleteAfterReboot ? .installsAfterRestart : .installed)
    }

    nonisolated func request(
        _ request: OSSystemExtensionRequest,
        didFailWithError error: any Error
    ) {
        let blocker = SystemExtensionActivationBlocker.classifying(error)
        log.error("system extension activation blocked: \(String(describing: blocker))")
        transition(to: .blocked(blocker))
    }

    // MARK: - Plumbing

    private nonisolated func transition(to state: SystemExtensionActivationState) {
        let observers = lock.withLock {
            () -> [@Sendable (SystemExtensionActivationState) -> Void] in
            storedState = state
            return self.observers
        }
        for observer in observers { observer(state) }
    }
}
