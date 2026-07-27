import Foundation
import RetreatCore
import SwiftUI
import UserNotifications

/// The product's entire notification surface (ui-spec §14).
///
/// Two, and there is no third. One when a Commitment becomes Degraded, because
/// a person who believes they are protected and is not deserves to be told once
/// (ADR 0018). One quiet line when a Commitment ends. No progress pings, no
/// encouragement, no blocked-attempt alerts — the last of those would need a
/// history Retreat deliberately does not keep (ADR 0011).
///
/// Modelling it as a closed enum is the point: adding a third kind means adding
/// a case, in front of the tests that enumerate them.
enum RetreatNotification: Hashable, Sendable {
    /// The one crossing into Degraded, while a Commitment is running.
    ///
    /// Only that crossing. ui-spec §14 lists two events and the App Map matrix
    /// gives Idle "Notifications: None", so a Mac that fails open with nothing
    /// running gets the full Degraded *treatment* and no banner: there is no
    /// Commitment being misrepresented, and the window says the rest.
    case becameDegraded(DegradedReason)

    /// The quiet end-of-Commitment line. Nothing is counted or compared
    /// (ADR 0011, App Map decision #7).
    case commitmentEnded

    /// One identifier per kind, so a redelivery replaces rather than stacks.
    var identifier: String {
        switch self {
        case .becameDegraded: "com.redspring.Retreat.notification.degraded"
        case .commitmentEnded: "com.redspring.Retreat.notification.commitment-ended"
        }
    }

    /// Plain language leads — never "Degraded — …" truncating in Notification
    /// Center (ux-overhaul wireframes). One title per reason, so two causes
    /// cannot read identically where the title stands alone (ticket 0011).
    var title: String {
        switch self {
        case .becameDegraded(let reason):
            switch reason {
            case .pathUnverified: "Retreat can’t verify blocking on this network"
            case .recoveringFromCorruption: "Retreat can’t verify blocking while it restores"
            case .failedOpen: "Retreat isn’t blocking right now"
            }
        case .commitmentEnded:
            ActiveCommitmentCopy.expiredTitle
        }
    }

    var body: String {
        switch self {
        case .becameDegraded(let reason):
            DegradedPresentation.describing(reason, subject: .commitment).detail
        case .commitmentEnded:
            ActiveCommitmentCopy.expiredBody
        }
    }
}

/// The seam onto `UserNotifications`.
///
/// It exists so the *decision* about when a notification is raised — the part
/// ADR 0018 constrains — can be tested without a notification centre, a signed
/// bundle, or a human to grant authorization. Posting is fire-and-forget by
/// design: nothing in Retreat's behaviour may depend on whether a banner was
/// shown.
@MainActor
protocol NotificationPosting: AnyObject {
    /// Asks for authorization if it has not been asked for yet.
    func requestAuthorizationIfNeeded()

    func post(_ notification: RetreatNotification)
}

/// Does nothing, on purpose.
///
/// The default for every model that is not the shipping app's: previews and
/// tests should not touch the user's notification centre, and a unit-test host
/// has no bundle to authorize.
@MainActor
final class InertNotificationPoster: NotificationPosting {
    /// `nonisolated` so it can stand as a default argument, which Swift
    /// evaluates outside the caller's isolation.
    nonisolated init() {}
    func requestAuthorizationIfNeeded() {}
    func post(_ notification: RetreatNotification) {}
}

/// The real thing.
///
/// **Where notifications are posted from, and why here.** The obvious source is
/// ticket 0006's ``EnforcementHealthEvent``, which the daemon emits exactly once
/// per crossing. But the daemon is a root `launchd` process with no login
/// session and no application bundle, and `UNUserNotificationCenter` requires
/// both — a root daemon cannot post a user notification at all. So the app
/// posts, driven by the health verdict that already rides ``DaemonStatus``, and
/// ``NotificationEdges`` reproduces the "exactly once per crossing" rule on this
/// side of the seam. The daemon's event hook is left unwired rather than wired
/// to something that cannot work.
///
/// **The cost of that choice**, stated rather than hidden: a crossing that
/// happens while the app is not running raises no notification. Enforcement is
/// unaffected — it never depended on the UI (ADR 0013) — and the moment the
/// window opens it shows the Degraded treatment in full. Ticket 0013's menu bar
/// extra is the surface that would narrow the gap.
@MainActor
final class UserNotificationPoster: NotificationPosting {
    private let center: UNUserNotificationCenter?
    private let delegate = QuietPresentationDelegate()
    private var hasRequestedAuthorization = false

    init() {
        // `UNUserNotificationCenter.current()` requires a real application
        // bundle and traps without one.
        center = Bundle.main.bundleIdentifier == nil ? nil : .current()
        center?.delegate = delegate
    }

    /// Asked for at first arm — see ``ActiveCommitmentModel``. macOS records the
    /// answer, so a second call after a decision prompts nobody; the flag is
    /// here so a status stream that reconnects does not queue up requests.
    func requestAuthorizationIfNeeded() {
        guard !hasRequestedAuthorization, let center else { return }
        hasRequestedAuthorization = true
        Task {
            _ = try? await center.requestAuthorization(options: [.alert])
        }
    }

    func post(_ notification: RetreatNotification) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        // No sound and no badge: Degraded is honest, not alarming, and the
        // expiry line is meant to be quiet (ui-spec §14, App Map decision #7).
        content.sound = nil
        content.interruptionLevel = .active

        let request = UNNotificationRequest(
            identifier: notification.identifier,
            content: content,
            trigger: nil
        )
        Task {
            try? await center.add(request)
        }
    }
}

/// Shows the banner even when Retreat is frontmost.
///
/// Without this macOS suppresses notifications for the active app. The Degraded
/// crossing can happen with the window open and buried behind other windows, and
/// suppressing it there would quietly turn "exactly one" into "sometimes none".
private final class QuietPresentationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) ->
            Void
    ) {
        completionHandler([.banner, .list])
    }
}

#if DEBUG

/// Records what would have been posted. The test double behind every
/// notification assertion.
@MainActor
final class RecordingNotificationPoster: NotificationPosting {
    private(set) var posted: [RetreatNotification] = []
    private(set) var authorizationRequests = 0

    init() {}

    func requestAuthorizationIfNeeded() {
        authorizationRequests += 1
    }

    func post(_ notification: RetreatNotification) {
        posted.append(notification)
    }
}

/// A stand-in for a notification banner, so the copy can be reviewed without a
/// signed build and a granted authorization.
private struct NotificationPreviewCard: View {
    let notification: RetreatNotification

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 8)
                .fill(.quaternary)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(notification.title).font(.system(size: 12, weight: .semibold))
                Text(notification.body)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 360, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Every notification Retreat can ever send, on one screen. If this preview
/// grows a third kind, something has gone wrong (ui-spec §14).
#Preview("Notifications — the whole surface") {
    VStack(alignment: .leading, spacing: 10) {
        ForEach(SampleCollection.everyNotification, id: \.self) { notification in
            NotificationPreviewCard(notification: notification)
        }
    }
    .padding()
}

#endif
