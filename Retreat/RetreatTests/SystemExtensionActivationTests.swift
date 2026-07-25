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

    @Test("An app outside /Applications is reported as such, not as a mystery")
    func unsupportedLocation() {
        #expect(
            SystemExtensionActivationBlocker.classifying(error(.unsupportedParentBundleLocation))
                == .appNotInApplications)
        #expect(
            SystemExtensionActivationBlocker.classifying(error(.extensionNotFound))
                == .appNotInApplications)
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
        let activator = SystemExtensionActivator()
        let submitted = activator.activateIfSupported(
            bundleURL: URL(fileURLWithPath: "/Users/someone/Downloads/Retreat.app"))

        #expect(!submitted)
        #expect(activator.state == .blocked(.appNotInApplications))
    }

    @Test("Observers hear the current state immediately, then every change")
    func observersHearTheCurrentStateAndThenChanges() {
        let activator = SystemExtensionActivator()
        let seen = Recorder()
        activator.observe { seen.append($0) }

        _ = activator.activateIfSupported(
            bundleURL: URL(fileURLWithPath: "/Users/someone/Downloads/Retreat.app"))

        #expect(seen.values == [.notRequested, .blocked(.appNotInApplications)])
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

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [SystemExtensionActivationState] = []

        func append(_ state: SystemExtensionActivationState) {
            lock.withLock { storage.append(state) }
        }

        var values: [SystemExtensionActivationState] { lock.withLock { storage } }
    }
}
