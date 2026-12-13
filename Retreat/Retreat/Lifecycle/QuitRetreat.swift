import AppKit
import Foundation
import RetreatIPC

/// Why AppKit is asking Retreat to terminate.
///
/// The distinction is load-bearing. ADR 0013 asks for a confirmation when *the
/// user* quits during a Commitment; story 59 asks that logout and ordinary
/// restart simply preserve enforcement. A modal raised during logout would put
/// Retreat in the way of the system's own lifecycle — and can cancel the logout
/// outright — to state something that is true either way.
enum QuitCause: Hashable, Sendable {
    /// Someone chose Quit.
    case userQuit

    /// macOS is logging out, restarting, or shutting down.
    case systemLogoutOrShutdown
}

/// What quitting Retreat means right now.
enum QuitRuling: Hashable, Sendable {
    /// Nothing is running that quitting could be mistaken for ending, or
    /// nothing a dialog would be welcome in front of. Quit proceeds without
    /// ceremony (stories 54, 59).
    case quitWithoutCeremony

    /// A Commitment is active and the user asked to quit. ADR 0013 permits that
    /// only after a confirmation stating what continues (story 57).
    case confirmEnforcementContinues
}

/// The rule behind the quit-during-a-Commitment dialog (ADR 0013, story 57).
///
/// It is a rule about *honesty*, not about resistance: quitting cannot weaken a
/// Commitment — the daemon holds it, and there is no word in the daemon's
/// vocabulary for stopping one — so the confirmation exists to make sure nobody
/// quits believing they have just ended something. The rest follows from that:
///
/// - **An unknown state quits silently.** The dialog's content is a promise
///   about a running Commitment, and Retreat does not make promises about state
///   it has not been told (ui-spec §2).
/// - **Logout and restart quit silently.** Nobody there is at risk of
///   misreading a quit they did not ask for, and enforcement survives both
///   regardless (story 59, ADR 0013).
enum QuitRetreat {
    static func ruling(for status: DaemonStatus?, cause: QuitCause = .userQuit) -> QuitRuling {
        guard cause == .userQuit else { return .quitWithoutCeremony }
        guard let status, status.isActive else { return .quitWithoutCeremony }
        return .confirmEnforcementContinues
    }
}

/// The quit dialog's words (ADR 0013, story 57; ux-overhaul wireframes,
/// Dialogs): two sentences, not a paragraph explaining logout, restart, and
/// reopening.
enum QuitCopy {
    static let title = "Quit Retreat?"

    /// Says the two things ADR 0013 requires: blocking runs to the end
    /// whatever happens to the app, and reopening brings the status back.
    ///
    /// - Parameter endTime: the projected end, already formatted (`"around
    ///   4:30 PM"`), or `nil` when Retreat cannot name one.
    static func body(endTime: String?) -> String {
        let duration = endTime.map { " until \($0)" } ?? ""
        return "Your Commitment continues in the background\(duration). Reopen Retreat to check blocking."
    }

    static let keepOpen = "Keep Open"
    static let quit = "Quit"
}

/// The app's termination policy.
///
/// Everything decidable lives in ``terminationReply()``, which takes no
/// `NSApplication` and can therefore be tested; ``applicationShouldTerminate(_:)``
/// is the adapter AppKit calls.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
final class RetreatAppDelegate: NSObject, NSApplicationDelegate {
    /// Where the termination policy reads the daemon's last word.
    ///
    /// Static because `@NSApplicationDelegateAdaptor` constructs the delegate
    /// itself — there is no initializer to hand a dependency to — and because a
    /// process has exactly one composition root and one termination policy.
    /// ``RetreatApp`` sets it at start-up, *before any window exists*, so a quit
    /// is answered correctly even if no window ever appeared.
    static var statusSource: @MainActor () -> DaemonStatus? = { nil }

    /// What should be on screen once Retreat has opened (ticket 0013).
    ///
    /// Static for the same reason as ``statusSource``, and set at start-up:
    /// the ruling depends on a preference the app owns and on the Apple event
    /// AppKit is handling right now.
    static var launchRuling: @MainActor () -> LaunchRuling = { .showMainWindow }

    /// Whether the menu bar extra is on screen, so the close button on the last
    /// window can decide between settling into the menu bar and quitting
    /// (``CloseWindow``). Static for the same reason as ``statusSource``.
    ///
    /// Defaults to shown — the direction that keeps the process alive, which
    /// with a menu bar extra actually present is the honest one.
    static var menuBarIsShown: @MainActor () -> Bool = { true }

    /// The instance's view of the same thing, so a test can answer for itself
    /// without touching process-wide state.
    var currentStatus: @MainActor () -> DaemonStatus? = { RetreatAppDelegate.statusSource() }

    /// Instance view of ``menuBarIsShown``, substituted the same way.
    var showsMenuBarExtra: @MainActor () -> Bool = { RetreatAppDelegate.menuBarIsShown() }

    /// Why the app is being asked to terminate. Substituted in tests, because
    /// the real answer comes from the Apple event AppKit is currently handling.
    var terminationCause: @MainActor () -> QuitCause = { QuitCause.ofCurrentAppleEvent() }

    /// Puts the confirmation on screen and answers whether to quit. Substituted
    /// in tests; there is no other way to keep a modal out of a test process.
    var confirmQuit: @MainActor () -> Bool = {
        QuitRetreat.runConfirmationAlert(status: RetreatAppDelegate.statusSource())
    }

    static var flushStorage: @MainActor () -> Void = {}

    func applicationWillTerminate(_ notification: Notification) {
        Self.flushStorage()
    }

    func applicationShouldTerminate(
        _ application: NSApplication
    ) -> NSApplication.TerminateReply {
        terminationReply()
    }

    /// The close button is not Quit (``CloseWindow``): with the menu bar extra
    /// shown, the last window closing leaves Retreat running there. Without
    /// this answer SwiftUI quits the whole process, menu bar and all.
    func applicationShouldTerminateAfterLastWindowClosed(
        _ application: NSApplication
    ) -> Bool {
        CloseWindow.endsTheProcess(showsMenuBarExtra: showsMenuBarExtra())
    }

    /// Settles a login launch into the menu bar (ADR 0013, story 66), and
    /// starts the watch that keeps the Dock icon in step with the windows.
    ///
    /// **Fails safe.** If the ruling cannot be read — the launch event is gone,
    /// the window has not been built yet — nothing is closed and Retreat opens
    /// exactly as it does today. The rule itself is ``LoginLaunch/ruling(cause:showsMenuBarExtra:)``
    /// and is tested; this adapter has only been reasoned about, because
    /// observing it needs a real login on a machine where the login item is
    /// registered (`docs/design/menu-bar.md`).
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Observed before the login-launch close below, so a launch that
        // settles into the menu bar also leaves the Dock.
        observeWindowsForDockPresence()

        guard Self.launchRuling() == .stayInTheMenuBar else { return }
        // Only windows a person would be looking at. The menu bar extra's
        // popover is a panel and cannot become main, so it is left alone.
        for window in NSApp.windows where window.isVisible && window.canBecomeMain {
            window.close()
        }
    }

    /// Keeps ``DockPresence`` true: the Dock icon leaves with the last window
    /// and returns with the first.
    ///
    /// `didBecomeMain` is the arrival signal because only person-facing windows
    /// can become main — the menu bar extra's panel cannot, so opening the menu
    /// never summons a Dock icon. `willClose` fires while the window still
    /// counts as visible, so the recount is deferred one turn of the run loop.
    private func observeWindowsForDockPresence() {
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(windowDidBecomeMain(_:)),
            name: NSWindow.didBecomeMainNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification, object: nil
        )
    }

    @objc private func windowDidBecomeMain(_ notification: Notification) {
        applyDockPresence()
    }

    @objc private func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { self.applyDockPresence() }
    }

    private func applyDockPresence() {
        let hasVisibleWindows = NSApp.windows.contains {
            $0.isVisible && $0.canBecomeMain
        }
        let policy = DockPresence.policy(hasVisibleWindows: hasVisibleWindows)
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Leaving accessory mode does not bring the app forward on its own;
        // without this the reopened window can come up behind whatever the
        // user was looking at.
        if policy == .regular {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Whether to quit, and what has to happen first.
    ///
    /// There is nothing here that could touch a Commitment. Both branches end
    /// in the process going away or staying, and the daemon's arming rule
    /// treats those identically while a Commitment is active.
    func terminationReply() -> NSApplication.TerminateReply {
        switch QuitRetreat.ruling(for: currentStatus(), cause: terminationCause()) {
        case .quitWithoutCeremony:
            return .terminateNow
        case .confirmEnforcementContinues:
            return confirmQuit() ? .terminateNow : .terminateCancel
        }
    }
}

extension QuitCause {
    /// Reads the quit reason out of the Apple event AppKit is handling.
    ///
    /// A `kAEQuitApplication` event carries a `kAEQuitReason` attribute when the
    /// quit came from logout, restart or shutdown rather than from a person
    /// choosing Quit. Anything this cannot positively identify as a system quit
    /// is treated as a user quit — the direction that *shows* the confirmation,
    /// because failing to explain a quit during a Commitment is the worse of the
    /// two mistakes.
    @MainActor
    static func ofCurrentAppleEvent() -> QuitCause {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
            event.eventID == AEEventID(kAEQuitApplication),
            let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        else { return .userQuit }

        let systemReasons: Set<OSType> = [
            OSType(kAELogOut), OSType(kAEReallyLogOut),
            OSType(kAEShowRestartDialog), OSType(kAERestart),
            OSType(kAEShowShutdownDialog), OSType(kAEShutDown),
        ]
        return systemReasons.contains(OSType(reason.enumCodeValue))
            ? .systemLogoutOrShutdown
            : .userQuit
    }
}

extension QuitRetreat {
    /// The projected end for the quit dialog's sentence, or `nil` when the
    /// status names none.
    @MainActor
    static func endTimeText(
        for status: DaemonStatus?,
        asOf now: Date = .now,
        formatter: ProjectedEndTimeFormatter = ProjectedEndTimeFormatter()
    ) -> String? {
        guard let status,
            let commitment = EnforcementStatus.describing(status, asOf: now).activeCommitment
        else { return nil }
        return formatter.text(for: commitment.projectedEndTime(asOf: now), asOf: now)
    }

    /// The real confirmation. Modal and synchronous, because
    /// `applicationShouldTerminate(_:)` has to answer in place, and an
    /// asynchronous quit dialog is a quit that can be raced.
    ///
    /// Both buttons are reachable by keyboard (ux-overhaul wireframes):
    /// Return keeps Retreat open, and Escape quits — the dialog informs, it
    /// does not trap.
    @MainActor
    static func runConfirmationAlert(status: DaemonStatus? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = QuitCopy.title
        alert.informativeText = QuitCopy.body(endTime: endTimeText(for: status))
        // "Keep Open" first, so it is the default button and Return keeps
        // Retreat where it is. Quitting during a Commitment is the deliberate
        // choice, not the reflex one.
        alert.addButton(withTitle: QuitCopy.keepOpen)
        alert.addButton(withTitle: QuitCopy.quit)

        // Said explicitly rather than left to AppKit's title-based defaults,
        // which look for a button called "Cancel" and find neither of these.
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[1].keyEquivalent = "\u{1b}"

        return alert.runModal() == .alertSecondButtonReturn
    }
}
