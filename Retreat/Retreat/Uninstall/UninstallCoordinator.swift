import Foundation
import RetreatCore
import RetreatIPC

/// What the app-side half of the uninstall managed to do.
///
/// Every field is a *problem*, not a success, so an outcome nobody filled in
/// reads as "went fine" only when nothing objected — and the completion dialog
/// names each thing that did.
struct UninstallOutcome: Hashable, Sendable {
    /// Why the system extension is still installed, or `nil` when it is not.
    var systemExtensionProblem: String?

    /// Why the launchd registration is still there, or `nil` when it is not.
    var daemonProblem: String?

    /// Why the Website and Group collection is still on disk, or `nil`.
    var collectionProblem: String?

    /// The one command that needs an administrator: the root-owned Commitment
    /// records the app cannot remove itself.
    var privilegedCommand: String

    var isCompleteSoFar: Bool {
        systemExtensionProblem == nil && daemonProblem == nil && collectionProblem == nil
    }
}

/// Deactivates the RetreatFilter system extension. macOS accepts this only from
/// the app bundle that owns the extension, which is why it is the app's step
/// rather than the daemon's.
@MainActor
protocol SystemExtensionDeactivating {
    /// - Returns: a reason it is still installed, or `nil` when it is gone.
    func deactivate() async -> String?
}

/// Unregisters the launch daemon with `SMAppService` — also only accepted from
/// the app bundle that registered it.
@MainActor
protocol DaemonUnregistering {
    /// - Returns: a reason it is still registered, or `nil` when it is gone.
    func unregister() -> String?
}

/// Deletes the app's own Website, Group and preference storage.
@MainActor
protocol CollectionRemoving {
    /// - Returns: a reason it is still there, or `nil` when it is gone.
    func removeCollection() -> String?
}

/// How the three uninstall dialogs reach a screen — a seam for the same reason
/// ``UpdateNoticePresenting`` is one: a modal cannot be put in front of a test
/// process.
@MainActor
protocol UninstallPresenting {
    func refuse(_ notice: UninstallRefusalNotice)

    /// Synchronous, because the answer decides whether the very next line starts
    /// taking Retreat apart.
    func confirm(_ prompt: UninstallPrompt) -> Bool

    func report(_ completion: UninstallCompletion)
}

/// The supported "Uninstall Retreat" action (ADR 0001, story 61).
///
/// Three properties are the whole point:
///
/// 1. **It asks the daemon, and it asks twice** — once before the confirmation
///    goes on screen and once after it comes back, over a status fetched for the
///    occasion. A dialog stays open for as long as a person takes to read it,
///    and a Commitment can start in that time.
/// 2. **Its refusal is not the only refusal.** The privileged half
///    (`RetreatDaemon --uninstall`) asks ``UninstallGate`` again, as root, over
///    state only root can read. Skipping this coordinator entirely gets a person
///    no further, which is what makes the refusal daemon-enforced rather than
///    UI-hidden.
/// 3. The daemon reserves the idle interval across macOS approval dialogs.
@MainActor
final class UninstallCoordinator {
    private let authority: any CommitmentAuthorityClient
    private let systemExtension: any SystemExtensionDeactivating
    private let daemon: any DaemonUnregistering
    private let collection: any CollectionRemoving
    private let presenter: any UninstallPresenting
    private let bundleURL: URL

    /// The last thing that happened, so a test can read the outcome the
    /// completion dialog was built from.
    private(set) var lastOutcome: UninstallOutcome?

    /// Whether anything was taken off the Mac in the last attempt. `false`
    /// after a refusal or a cancellation, and the property the refusal tests
    /// assert on.
    private(set) var didRemoveAnything = false

    init(
        authority: any CommitmentAuthorityClient,
        systemExtension: any SystemExtensionDeactivating,
        daemon: any DaemonUnregistering,
        collection: any CollectionRemoving,
        presenter: any UninstallPresenting,
        bundleURL: URL = Bundle.main.bundleURL
    ) {
        self.authority = authority
        self.systemExtension = systemExtension
        self.daemon = daemon
        self.collection = collection
        self.presenter = presenter
        self.bundleURL = bundleURL
    }

    /// Runs the supported uninstall, or explains why it will not.
    private(set) var isRunning = false

    func uninstall() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        didRemoveAnything = false
        lastOutcome = nil

        if let refusal = await refusalNow() {
            presenter.refuse(UninstallCopy.refusal(refusal))
            return
        }

        guard presenter.confirm(UninstallCopy.prompt) else { return }

        // Asked again on the other side of the dialog. Nothing suspends between
        // this ruling and the first removal below.
        if let refusal = await refusalNow() {
            presenter.refuse(UninstallCopy.refusal(refusal))
            return
        }

        let id = UUID()
        guard (try? await authority.maintenance(.reserve(id))) != nil else {
            presenter.refuse(UninstallCopy.refusal(.enforcementStateUnknown))
            return
        }
        // An approval dialog can outlive the 120-second lease. Refresh it
        // while waiting and require a fresh grant before the next step.
        let renewal = Task { [authority] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(40))
                    try await authority.maintenance(.reserve(id))
                } catch { return }
            }
        }
        var outcome = UninstallOutcome(privilegedCommand: "")
        outcome.systemExtensionProblem = await systemExtension.deactivate()
        renewal.cancel()
        await renewal.value
        if outcome.systemExtensionProblem == nil {
            didRemoveAnything = true
            if (try? await authority.maintenance(.reserve(id))) != nil {
                outcome.daemonProblem = daemon.unregister()
            } else {
                outcome.daemonProblem = "Retreat lost contact with background protection. Try again."
            }
        }
        if outcome.systemExtensionProblem != nil || outcome.daemonProblem != nil {
            _ = try? await authority.maintenance(.finish(id))
        } else {
            outcome.collectionProblem = collection.removeCollection()
            outcome.privilegedCommand = Self.privilegedCommand(forBundleAt: bundleURL)
                + " --reservation \(id.uuidString)"
        }

        lastOutcome = outcome
        presenter.report(UninstallCopy.completion(for: outcome))
    }

    /// The daemon's answer, now, as a refusal or `nil`.
    ///
    /// One method rather than two spellings of the same three lines, so the
    /// property that matters — *every* removal is preceded by this exact
    /// question — is visible at both call sites. A daemon that does not answer
    /// produces `nil`, which the gate reads as "no answer", never as "nothing
    /// is running".
    private func refusalNow() async -> UninstallRefusalCause? {
        let status = try? await authority.status()
        if case .refused(let cause) = UninstallGate.ruling(for: status) { return cause }
        return nil
    }

    /// `sudo "/Applications/Retreat.app/Contents/Library/Helpers/RetreatDaemon.app/Contents/MacOS/RetreatDaemon" --uninstall`
    ///
    /// Built from the running bundle rather than hard-coded, so a Retreat that
    /// lives somewhere unusual still prints a command that works. The path is
    /// quoted and its quotes escaped: a bundle can be anywhere, including a
    /// folder with a space or an apostrophe in its name.
    ///
    /// It goes through the daemon's app-like wrapper because that is where the
    /// executable lives — the wrapper is what can embed the provisioning profile
    /// authorizing the daemon's restricted entitlement (issue #82). The path is
    /// long, and it is the one that works; a person copying it into Terminal
    /// copies the whole line.
    static func privilegedCommand(forBundleAt bundleURL: URL) -> String {
        let executable = bundleURL
            .appendingPathComponent(
                "Contents/Library/Helpers/RetreatDaemon.app/Contents/MacOS/RetreatDaemon"
            )
            .standardizedFileURL
            .path
        let escaped = executable
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "`", with: "\\`")
        return "sudo \"\(escaped)\" --uninstall"
    }
}
