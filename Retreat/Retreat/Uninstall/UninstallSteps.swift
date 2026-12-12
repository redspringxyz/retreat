import AppKit
import Foundation
import RetreatIPC
import RetreatStorage
import ServiceManagement
import SystemExtensions
import os

/// Asks macOS to deactivate the RetreatFilter system extension.
///
/// **Not covered by an automated test, and it cannot be** — the same limit
/// ``SystemExtensionActivator`` documents. A system extension cannot be
/// installed or removed by a test process: it needs a Developer ID signature, a
/// provisioning profile, the app in `/Applications` and a human at System
/// Settings. What *is* tested is everything around it: that this is never
/// reached during a Commitment, and that a refusal from macOS is reported
/// rather than swallowed.
///
/// Deactivation is only accepted from the app bundle that owns the extension,
/// which is why this step is the app's and not the root daemon's.
@MainActor
final class SystemExtensionDeactivator: NSObject, SystemExtensionDeactivating,
    OSSystemExtensionRequestDelegate
{
    private let bundleIdentifier: String
    private let queue: DispatchQueue
    private let log = Logger(subsystem: "com.redspring.Retreat", category: "uninstall")

    /// Resumed exactly once by whichever delegate callback arrives first.
    private var completion: CheckedContinuation<String?, Never>?

    init(
        bundleIdentifier: String = SystemExtensionActivator.providerBundleIdentifier,
        queue: DispatchQueue = DispatchQueue(label: "com.redspring.Retreat.uninstall")
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.queue = queue
    }

    func deactivate() async -> String? {
        await withCheckedContinuation { continuation in
            completion = continuation
            let request = OSSystemExtensionRequest.deactivationRequest(
                forExtensionWithIdentifier: bundleIdentifier,
                queue: queue
            )
            request.delegate = self
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }

    private func finish(_ problem: String?) {
        guard let continuation = completion else { return }
        completion = nil
        continuation.resume(returning: problem)
    }

    nonisolated func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension replacement: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        // Unreachable for a deactivation, and answered anyway because the
        // protocol requires it.
        .replace
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        // macOS is showing its own prompt. Nothing to do but wait for the
        // result callback that follows.
    }

    nonisolated func request(
        _ request: OSSystemExtensionRequest,
        didFinishWithResult result: OSSystemExtensionRequest.Result
    ) {
        Task { @MainActor in
            self.finish(
                result == .willCompleteAfterReboot
                    ? "macOS finishes removing it at the next restart"
                    : nil
            )
        }
    }

    nonisolated func request(
        _ request: OSSystemExtensionRequest,
        didFailWithError error: any Error
    ) {
        let code = (error as NSError).code
        // `extensionNotFound` means there is nothing installed to deactivate,
        // which is the desired end state, not a problem.
        let alreadyGone =
            (error as NSError).domain == OSSystemExtensionErrorDomain
            && OSSystemExtensionError.Code(rawValue: code) == .extensionNotFound

        log.error("system extension deactivation: \(error.localizedDescription)")
        Task { @MainActor in
            self.finish(alreadyGone ? nil : error.localizedDescription)
        }
    }
}

/// Unregisters the launch daemon.
///
/// The counterpart ``DaemonRegistration`` deliberately does not have: removing
/// enforcement components is the supported uninstaller's business, so the call
/// lives here, behind ``UninstallCoordinator``'s refusal, rather than in the
/// module every presentation process links.
@MainActor
struct SMAppServiceDaemonUnregistration: DaemonUnregistering {
    func unregister() -> String? {
        do {
            try DaemonRegistration.service.unregister()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// Deletes `~/Library/Application Support/Retreat/` — the Websites, Groups and
/// preferences. The daemon's own records are elsewhere, root-owned, and are the
/// privileged step's business.
@MainActor
struct CollectionDirectoryRemoval: CollectionRemoving {
    func removeCollection() -> String? {
        CollectionStore.flushPendingWrites()
        guard let directory = try? CollectionStore.applicationSupportDirectory() else {
            return "Retreat couldn’t locate the collection folder."
        }
        do {
            try FaviconStore.shared.removeCache()
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
            OnboardingModel.forgetCompletion(in: .standard)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// The three real uninstall dialogs.
///
/// `NSAlert` rather than a SwiftUI sheet, for the reason ``UpdateNotices``
/// gives: the action can be taken from Settings with no main window on screen.
@MainActor
struct UninstallDialogs: UninstallPresenting {
    nonisolated init() {}

    func refuse(_ notice: UninstallRefusalNotice) {
        let alert = NSAlert()
        alert.messageText = notice.title
        alert.informativeText = notice.body
        alert.addButton(withTitle: notice.acknowledgeTitle)
        alert.runModal()
    }

    func confirm(_ prompt: UninstallPrompt) -> Bool {
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = prompt.body
        alert.addButton(withTitle: prompt.confirmTitle)
        alert.addButton(withTitle: prompt.cancelTitle)

        // Uninstalling deletes a person's Websites and Groups, so Return does
        // not do it: the default button is Cancel and uninstalling is the
        // deliberate press. The same shape the staged-update prompt uses.
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"

        return alert.runModal() == .alertFirstButtonReturn
    }

    func report(_ completion: UninstallCompletion) {
        let alert = NSAlert()
        alert.messageText = completion.title
        alert.informativeText = completion.body
        guard !completion.command.isEmpty else {
            alert.addButton(withTitle: completion.doneTitle)
            alert.runModal()
            return
        }
        alert.addButton(withTitle: completion.copyCommandTitle)
        alert.addButton(withTitle: completion.doneTitle)

        // The Terminal step as a copyable field, not a line of prose
        // (ux-overhaul wireframes, Dialogs).
        let field = NSTextField(string: completion.command)
        field.isEditable = false
        field.isSelectable = true
        field.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        field.lineBreakMode = .byTruncatingMiddle
        field.frame = NSRect(x: 0, y: 0, width: 340, height: 22)
        alert.accessoryView = field

        // The dialog stays open after Copy: copying the command is not
        // finishing the uninstall, and closing on it would lose the checklist
        // the person is still following.
        while alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(completion.command, forType: .string)
        }
    }
}
