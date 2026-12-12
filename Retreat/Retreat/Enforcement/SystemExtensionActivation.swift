import Foundation
import SystemExtensions
import RetreatIPC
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
    case invalidSignature(code: Int)
    case differentBuild
    case timedOut

    /// Another request replaced this one — ordinary when activation is
    /// requested twice, and not worth telling anyone about.
    case superseded

    /// The app is not where macOS requires it to be: a copy of Retreat that has
    /// not been moved to /Applications.
    ///
    /// Only ever reported when the app's location actually supports the claim.
    /// "Move Retreat to your Applications folder" is an instruction nobody can
    /// follow from `/Applications`, and ui-spec §2 principle 2 does not allow
    /// Retreat to invent a cause — so the reality cross-check in
    /// ``classifying(_:bundleAt:)`` stands between this case and the panel that
    /// renders it.
    case appNotInApplications

    /// macOS reported that it could not find the extension to activate.
    ///
    /// Its own case rather than ``appNotInApplications``: the extension is
    /// embedded in the app bundle, so on a copy of Retreat that verifiably
    /// carries it this is not a location problem and Retreat cannot attribute it
    /// further. The raw code travels with it so what a person is shown, and what
    /// the log holds, name the same number.
    case extensionNotFound(code: Int)

    /// Anything else, kept as its raw code so a diagnostic can be specific
    /// without this enum having to enumerate every `OSSystemExtensionError`.
    case other(code: Int)

    /// Classifies what macOS returned, cross-checked against where this copy of
    /// Retreat is actually running.
    ///
    /// The cross-check is the point. `unsupportedParentBundleLocation` from an
    /// app that *is* under `/Applications` is a contradiction, and the honest
    /// answer to a contradiction is the raw code rather than the tidy story —
    /// the tidy story here was a numbered fix ("quit Retreat, move it to
    /// Applications") that its reader had already done.
    nonisolated static func classifying(
        _ error: any Error,
        bundleAt bundleURL: URL = Bundle.main.bundleURL
    ) -> SystemExtensionActivationBlocker {
        let code = (error as NSError).code
        guard (error as NSError).domain == OSSystemExtensionErrorDomain,
            let known = OSSystemExtensionError.Code(rawValue: code)
        else {
            return .other(code: code)
        }
        switch known {
        case .authorizationRequired: return .approvalRefused
        case .codeSignatureInvalid: return .invalidSignature(code: code)
        case .requestSuperseded: return .superseded
        case .extensionNotFound: return .extensionNotFound(code: code)
        case .unsupportedParentBundleLocation:
            return AppBundleLocation.isUnderApplications(bundleURL)
                ? .other(code: code)
                : .appNotInApplications
        default: return .other(code: code)
        }
    }
}

/// The properties request can return multiple generations of one identifier.
struct InstalledExtension: Equatable {
    let build: String
    let enabled: Bool
    let awaitingApproval: Bool
    let uninstalling: Bool

    static func state(
        for records: [Self], expectedBuild: String
    ) -> SystemExtensionActivationState {
        let installed = records.filter { !$0.uninstalling }
        let matching = installed.filter { $0.build == expectedBuild }
        if matching.contains(where: { $0.enabled && !$0.awaitingApproval }) { return .installed }
        if matching.contains(where: \.awaitingApproval) { return .awaitingApproval }
        if !matching.isEmpty { return .blocked(.approvalRefused) }
        if !installed.isEmpty { return .blocked(.differentBuild) }
        return records.contains(where: { $0.build == expectedBuild })
            ? .installsAfterRestart : .notRequested
    }
}

/// All requests use the main queue. A late callback must still own its slot
/// before it can change a row or authorize replacement.
@MainActor
final class SystemExtensionActivator: NSObject, @preconcurrency OSSystemExtensionRequestDelegate {
    nonisolated static let providerBundleIdentifier = "com.redspring.Retreat.filter"
    private let bundleIdentifier: String
    private let bundleURL: URL
    private let build: String
    private let submit: (OSSystemExtensionRequest) -> Void
    private let authority: (any CommitmentAuthorityClient)?
    private var inspection: OSSystemExtensionRequest?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var activation: OSSystemExtensionRequest?
    private var reservation: UUID?
    private var replacementDeadline: ContinuousClock.Instant?
    private var observers: [@Sendable (SystemExtensionActivationState) -> Void] = []
    private(set) var state: SystemExtensionActivationState = .notRequested
    private(set) var installedBuilds: [String] = []

    init(
        bundleIdentifier: String = SystemExtensionActivator.providerBundleIdentifier,
        bundleURL: URL = Bundle.main.bundleURL,
        build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
        authority: (any CommitmentAuthorityClient)? = nil,
        submit: @escaping (OSSystemExtensionRequest) -> Void = {
            OSSystemExtensionManager.shared.submitRequest($0)
        }
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.bundleURL = bundleURL
        self.build = build
        self.authority = authority
        self.submit = submit
    }

    func observe(_ observer: @escaping @Sendable (SystemExtensionActivationState) -> Void) {
        observers.append(observer)
        observer(state)
    }

    nonisolated static func supportsActivation(fromBundleAt url: URL) -> Bool {
        AppBundleLocation.isUnderApplications(url)
    }

    func inspect() async {
        guard Self.supportsActivation(fromBundleAt: bundleURL) else {
            transition(to: .blocked(.appNotInApplications))
            return
        }
        guard activation == nil, reservation == nil, state != .installsAfterRestart else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
            guard inspection == nil else { return }
            let request = OSSystemExtensionRequest.propertiesRequest(
                forExtensionWithIdentifier: bundleIdentifier, queue: .main
            )
            inspection = request
            start(request, timeout: .seconds(8))
        }
    }

    @discardableResult
    func activateIfSupported() -> Bool {
        guard Self.supportsActivation(fromBundleAt: bundleURL) else {
            transition(to: .blocked(.appNotInApplications))
            return false
        }
        guard inspection == nil, activation == nil, reservation == nil else { return false }
        switch state {
        case .installed, .installsAfterRestart, .awaitingApproval, .requesting:
            return false
        case .blocked(.differentBuild):
            // Replacing an older provider can interrupt an active Commitment.
            // The daemon excludes activation while this short lease is held.
            guard let authority else { return false }
            let id = UUID()
            reservation = id
            transition(to: .requesting)
            Task {
                let deadline = ContinuousClock.now.advanced(by: .seconds(100))
                do {
                    let status = try await authority.status()
                    guard status.compatibility?.isCompatibleWithClient == true,
                        status.compatibility?.capabilities.contains("maintenance") == true,
                        status.commitment == .idle else {
                        reservation = nil
                        transition(to: .blocked(.differentBuild))
                        return
                    }
                    _ = try await authority.maintenance(.reserve(id))
                    replacementDeadline = deadline
                    activate()
                } catch {
                    reservation = nil
                    transition(to: .blocked(.differentBuild))
                }
            }
        case .blocked, .notRequested:
            activate()
        }
        return true
    }

    private func activate() {
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: bundleIdentifier, queue: .main
        )
        activation = request
        transition(to: .requesting)
        start(request, timeout: .seconds(90))
    }

    private func start(_ request: OSSystemExtensionRequest, timeout: Duration) {
        request.delegate = self
        submit(request)
        Task { [weak self, weak request] in
            try? await Task.sleep(for: timeout)
            guard let self, let request else { return }
            if request === inspection {
                finishInspection(.blocked(.timedOut))
            } else if request === activation {
                finishActivation(.blocked(.timedOut))
            }
        }
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        guard request === inspection else { return }
        let records = properties.filter { $0.bundleIdentifier == bundleIdentifier }.map {
            InstalledExtension(build: $0.bundleVersion, enabled: $0.isEnabled,
                               awaitingApproval: $0.isAwaitingUserApproval, uninstalling: $0.isUninstalling)
        }
        installedBuilds = records.filter { !$0.uninstalling }.map(\.build).sorted()
        finishInspection(InstalledExtension.state(for: records, expectedBuild: build))
    }

    func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension replacement: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        guard request === activation, let replacementDeadline, .now < replacementDeadline,
            existing.bundleIdentifier == bundleIdentifier,
            replacement.bundleIdentifier == bundleIdentifier, replacement.bundleVersion == build,
            existing.bundleVersion.compare(build, options: .numeric) == .orderedAscending
        else { return .cancel }
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        guard request === activation else { return }
        transition(to: .awaitingApproval)
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        guard request === activation else { return }
        if result == .willCompleteAfterReboot {
            finishActivation(.installsAfterRestart)
        } else {
            // Submission success alone says nothing about the enabled build.
            finishActivation(.requesting)
            Task { await inspect() }
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: any Error) {
        let failure = SystemExtensionActivationState.blocked(.classifying(error, bundleAt: bundleURL))
        if request === activation { finishActivation(failure) }
        if request === inspection { finishInspection(failure) }
    }

    private func finishInspection(_ result: SystemExtensionActivationState) {
        inspection = nil
        transition(to: result)
        let continuations = waiters
        waiters.removeAll()
        for waiter in continuations { waiter.resume() }
    }

    private func finishActivation(_ result: SystemExtensionActivationState) {
        activation = nil
        if let reservation {
            self.reservation = nil
            replacementDeadline = nil
            Task { _ = try? await authority?.maintenance(.finish(reservation)) }
        }
        transition(to: result)
    }

    private func transition(to state: SystemExtensionActivationState) {
        guard self.state != state else { return }
        self.state = state
        Logger(subsystem: "com.redspring.Retreat", category: "setup").info(
            "extension=\(String(describing: state), privacy: .public)"
        )
        for observer in observers { observer(state) }
    }
}
