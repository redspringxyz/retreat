import Foundation
import SystemExtensions
import Testing

@testable import Retreat

/// What a person gets told about the RetreatFilter system extension.
///
/// The installation itself cannot be tested — it needs a Developer ID
/// signature, a provisioning profile carrying the Network Extension
/// capability, the app in `/Applications`, and a human at System Settings. The
/// mapping from what macOS returns to what Retreat says about it *can* be, and
/// that is the part ticket 0012's onboarding surface will render.
///
/// `@MainActor` for the same reason as the other app-target suites: it states
/// the isolation the target's default would otherwise supply, and CI's older
/// toolchain does not honour that default.
@MainActor
struct SystemExtensionActivationTests {
    func error(_ code: OSSystemExtensionError.Code) -> NSError {
        NSError(domain: OSSystemExtensionErrorDomain, code: code.rawValue)
    }

    @Test("A refused approval is reported as refused, not as a retryable failure")
    func refusedApprovalIsDistinct() {
        #expect(
            SystemExtensionActivationBlocker.classifying(error(.authorizationRequired))
                == .approvalRefused)
    }

    @Test("A superseded request is its own case, so nobody is told about a duplicate")
    func supersededRequest() {
        #expect(
            SystemExtensionActivationBlocker.classifying(error(.requestSuperseded))
                == .superseded)
    }

    /// The bundle location is *injected* everywhere below. A test that read
    /// `Bundle.main` would be asking where the test runner happens to live, and
    /// the rule under test is precisely about not confusing one bundle's location
    /// with another's error.
    let inApplications = URL(fileURLWithPath: "/Applications/Retreat.app")
    let inDownloads = URL(fileURLWithPath: "/Users/someone/Downloads/Retreat.app")

    @Test("An app outside /Applications is reported as such, not as a mystery")
    func unsupportedLocation() {
        #expect(
            SystemExtensionActivationBlocker.classifying(
                error(.unsupportedParentBundleLocation),
                bundleAt: inDownloads
            ) == .appNotInApplications)
    }

    /// The false diagnosis issue #55 opened on. "Move Retreat to your
    /// Applications folder" is not something a person running Retreat from
    /// `/Applications` can do, and ui-spec §2 principle 2 does not let Retreat
    /// invent the cause it wishes it had.
    @Test("A location complaint from /Applications is contradicted by reality, so it is not told")
    func locationComplaintFromApplicationsIsNotRepeated() {
        let blocker = SystemExtensionActivationBlocker.classifying(
            error(.unsupportedParentBundleLocation),
            bundleAt: inApplications
        )

        #expect(blocker != .appNotInApplications)
        #expect(
            blocker
                == .other(code: OSSystemExtensionError.Code.unsupportedParentBundleLocation.rawValue)
        )
    }

    /// `extensionNotFound` and `unsupportedParentBundleLocation` used to be the
    /// same answer. They are different failures, and only one of them is about
    /// where the app is.
    @Test("A not-found extension is its own answer, wherever the app is, and keeps its code")
    func extensionNotFoundIsNotALocationProblem() {
        let code = OSSystemExtensionError.Code.extensionNotFound.rawValue

        for bundle in [inApplications, inDownloads] {
            #expect(
                SystemExtensionActivationBlocker.classifying(
                    error(.extensionNotFound),
                    bundleAt: bundle
                ) == .extensionNotFound(code: code))
        }
    }

    @Test("A rejected filter signature leads to replacement guidance without a Settings detour")
    func signatureRefusal() throws {
        let blocker = SystemExtensionActivationBlocker.classifying(error(.codeSignatureInvalid))
        let approval = PrivilegedComponentApproval(systemExtension: .blocked(blocker))
        let obstacle = try #require(approval.obstacle)
        #expect(obstacle == .invalidSignature(code: 8))
        let recovery = PrivilegedComponentRecovery(component: .systemExtension, obstacle: obstacle)
        #expect(recovery.body.contains("code 8"))
        #expect(recovery.body.contains("notarization"))
        #expect(recovery.destination == nil)
        let foreign = NSError(domain: "com.example.other", code: 8)
        #expect(SystemExtensionActivationBlocker.classifying(foreign) == .other(code: 8))
    }

    @Test("An unrecognised blocker keeps its code rather than being flattened")
    func unrecognisedBlockerKeepsItsCode() {
        #expect(
            SystemExtensionActivationBlocker.classifying(error(.validationFailed))
                == .other(code: OSSystemExtensionError.Code.validationFailed.rawValue))

        let foreign = NSError(domain: "com.example.other", code: 42)
        #expect(SystemExtensionActivationBlocker.classifying(foreign) == .other(code: 42))
    }

    @Test("Only /Applications supports activation")
    func onlyApplicationsSupportsActivation() {
        #expect(
            SystemExtensionActivator.supportsActivation(
                fromBundleAt: URL(fileURLWithPath: "/Applications/Retreat.app")))
        #expect(
            SystemExtensionActivator.supportsActivation(
                fromBundleAt: URL(fileURLWithPath: "/Applications/Tools/Retreat.app")))
        #expect(
            !SystemExtensionActivator.supportsActivation(
                fromBundleAt: URL(fileURLWithPath: "/Users/someone/Downloads/Retreat.app")))
        #expect(
            !SystemExtensionActivator.supportsActivation(
                fromBundleAt: URL(fileURLWithPath: "/Users/someone/Applications/Retreat.app")))
    }

    @Test("A fresh activator has asked for nothing")
    func freshActivatorHasAskedForNothing() {
        #expect(SystemExtensionActivator().state == .notRequested)
    }

    @Test("Running from outside /Applications reports the reason instead of asking")
    func runningOutsideApplicationsReportsTheReason() {
        let activator = SystemExtensionActivator(bundleURL: inDownloads)
        let submitted = activator.activateIfSupported()

        #expect(!submitted)
        #expect(activator.state == .blocked(.appNotInApplications))
    }

    @Test("Observers hear the current state immediately, then every change")
    func observersHearTheCurrentStateAndThenChanges() {
        let activator = SystemExtensionActivator(bundleURL: inDownloads)
        let seen = Recorder()
        activator.observe { seen.append($0) }

        _ = activator.activateIfSupported()

        #expect(seen.values == [.notRequested, .blocked(.appNotInApplications)])
    }

    @Test("Multiple generations only approve the enabled, current, installed build")
    func installedExtensionSelection() {
        let old = InstalledExtension(build: "1", enabled: true, awaitingApproval: false, uninstalling: true)
        let pending = InstalledExtension(build: "4", enabled: false, awaitingApproval: true, uninstalling: false)
        let current = InstalledExtension(build: "4", enabled: true, awaitingApproval: false, uninstalling: false)
        #expect(InstalledExtension.state(for: [old], expectedBuild: "4") == .notRequested)
        #expect(InstalledExtension.state(for: [old], expectedBuild: "1") == .installsAfterRestart)
        #expect(InstalledExtension.state(for: [old, pending], expectedBuild: "4") == .awaitingApproval)
        #expect(InstalledExtension.state(for: [old, current], expectedBuild: "4") == .installed)
        #expect(InstalledExtension.state(for: [current], expectedBuild: "5") == .blocked(.differentBuild))
        #expect(InstalledExtension.state(for: [], expectedBuild: "4") == .notRequested)
    }

    @Test("Duplicate activation and superseded delegate callbacks cannot replace a newer request")
    func activationIsSingleFlightAndFenced() throws {
        var requests: [OSSystemExtensionRequest] = []
        let activator = SystemExtensionActivator(bundleURL: inApplications) { requests.append($0) }
        #expect(activator.activateIfSupported())
        let first = try #require(requests.first)
        activator.requestNeedsUserApproval(first)
        #expect(!activator.activateIfSupported())
        #expect(requests.count == 1)
        activator.request(first, didFailWithError: error(.authorizationRequired))
        #expect(activator.state == .blocked(.approvalRefused))
        #expect(activator.activateIfSupported())
        activator.request(first, didFinishWithResult: .completed)
        #expect(activator.state == .requesting)
        #expect(requests.count == 2)
    }

    @Test("Only settled states end the wait")
    func settledStates() {
        #expect(!SystemExtensionActivationState.notRequested.isSettled)
        #expect(!SystemExtensionActivationState.requesting.isSettled)
        #expect(!SystemExtensionActivationState.awaitingApproval.isSettled)
        #expect(SystemExtensionActivationState.installed.isSettled)
        #expect(SystemExtensionActivationState.installsAfterRestart.isSettled)
        #expect(SystemExtensionActivationState.blocked(.superseded).isSettled)
    }

    /// What an observer heard, in order.
    ///
    /// `nonisolated` is stated rather than inherited: the activator calls
    /// observers back outside any actor, and the target's default isolation must
    /// not decide whether that compiles.
    nonisolated final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [SystemExtensionActivationState] = []

        func append(_ state: SystemExtensionActivationState) {
            lock.withLock { storage.append(state) }
        }

        var values: [SystemExtensionActivationState] { lock.withLock { storage } }
    }
}
