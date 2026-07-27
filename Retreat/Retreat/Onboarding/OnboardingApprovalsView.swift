import SwiftUI

/// Step 2 — the macOS approval hand-off (App Map decision #4, Hard States
/// wireframe A1/A2).
///
/// The highest-friction moment in the product, and the whole design of it is
/// one sentence: **Retreat watches, the person acts.** Every row flips on macOS
/// granting an approval. There is no "I've done it" button anywhere, because a
/// person's assertion is not evidence, and a checklist that could be ticked by
/// hand would be a checklist that lies.
struct OnboardingApprovalsView: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        OnboardingStepLayout {
            VStack(alignment: .leading, spacing: 20) {
                OnboardingHeader(
                    title: OnboardingCopy.approvalsTitle,
                    subtitle: OnboardingCopy.approvalsSubtitle
                )

                VStack(spacing: 10) {
                    ForEach(model.rows) { row in
                        PrivilegedComponentRowView(row: row)
                    }
                }

                // The one macOS ask this checklist cannot watch for: the
                // filter-content consent alert is raised by the daemon's first
                // configuration save, on macOS's schedule, and Allow is
                // required. Said here so it arrives expected (issue #93).
                Text(OnboardingCopy.approvalsFilterAlertComing)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // Inline, under the rows, never a sheet over them: the App Map's
                // dialog inventory gives this state "inline recovery paths only",
                // and the checklist has to stay readable — the other component
                // may still be moving while this one is stuck.
                if let recovery = model.recovery {
                    PrivilegedComponentRecoveryView(
                        recovery: recovery,
                        recheck: model.recheck,
                        onOpenSettings: model.openSystemSettings,
                        onTryAgain: model.tryApprovalsAgain
                    )
                }
            }
        } footer: {
            footer
        }
    }

    /// The deep link is persistent — present whether or not anything is stuck,
    /// because the walk to System Settings is the part people get lost on. It is
    /// not offered when the shown recovery has no pane behind it: the fix for an
    /// app in the wrong folder is in the Finder, and a button to System Settings
    /// beside those instructions is a wrong turn with a label on it (issue #55).
    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if model.offersSystemSettings {
                Button(OnboardingCopy.openSystemSettings, action: model.openSystemSettings)
                    .buttonStyle(.borderedProminent)
            }

            Text(OnboardingCopy.approvalsAdvanceOnTheirOwn)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One checklist row: a state mark, what the component is, and where its
/// approval currently stands.
struct PrivilegedComponentRowView: View {
    let row: PrivilegedComponentRow

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            mark
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.label)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(row.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if let badge = row.watchingBadge {
                Text(badge)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(EdgeInsets(top: 13, leading: 14, bottom: 13, trailing: 14))
        .background(background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(border, lineWidth: row.isWatching ? 1.5 : 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }

    /// Shape as well as colour, so the three states are legible without it —
    /// the same rule the Degraded treatment keeps.
    @ViewBuilder
    private var mark: some View {
        switch row.approval {
        case .approved:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 19))
                .foregroundStyle(.white, Color.green)
        case .waiting:
            ZStack {
                Circle().strokeBorder(Color.accentColor, lineWidth: 2)
                Circle().fill(Color.accentColor).frame(width: 8, height: 8)
            }
        case .notRequested:
            Circle().strokeBorder(.tertiary, lineWidth: 1.5)
        case .needsRecovery:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(DegradedStyle.tint)
        }
    }

    private var background: Color {
        switch row.approval {
        case .approved: Color.green.opacity(0.08)
        case .waiting: Color.accentColor.opacity(0.07)
        case .needsRecovery: DegradedStyle.tint.opacity(DegradedStyle.surfaceOpacity)
        case .notRequested: Color.clear
        }
    }

    private var border: Color {
        switch row.approval {
        case .approved: Color.green.opacity(0.35)
        case .waiting: Color.accentColor
        case .needsRecovery: DegradedStyle.tint.opacity(0.45)
        case .notRequested: Color.secondary.opacity(0.25)
        }
    }
}

/// The denied/stuck recovery panel: the likely cause, the numbered fix, a deep
/// link to the exact pane, and a Try again that is a convenience rather than
/// the mechanism — detection never stopped (Hard States wireframe A2).
///
/// Amber, never red, and no "skip" beside it. Nothing here has gone wrong with
/// the user's Mac; an approval has not been granted yet, and the panel's job is
/// to say how to grant it.
struct PrivilegedComponentRecoveryView: View {
    let recovery: PrivilegedComponentRecovery

    /// What the last "Try again" found, while it is still worth saying.
    var recheck: ApprovalsRecheck?

    let onOpenSettings: () -> Void
    let onTryAgain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(DegradedStyle.tint)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 5) {
                    Text(recovery.heading)
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(recovery.body)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                Text(recovery.stepsHeading)
                    .font(.system(size: 12.5, weight: .semibold))
                ForEach(Array(recovery.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).")
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                        Text(step)
                            .font(.system(size: 12.5))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack(spacing: 10) {
                if let openTitle = recovery.openTitle {
                    Button(openTitle, action: onOpenSettings)
                        .buttonStyle(.borderedProminent)
                }
                Button(recovery.tryAgainTitle, action: onTryAgain)
                Spacer(minLength: 0)
            }

            // The acknowledgment sits under the button that earned it, and
            // fades on its own. Pressing Try again and seeing nothing at all
            // was how this button came to read as broken (issue #55).
            //
            // It is the feedback for the only safe action on this panel, so it
            // is drawn to be read: full-contrast text at the size of the
            // numbered steps, on its own amber card — the same treatment
            // ``DegradedHint`` gives a line that has to survive an amber
            // surface. As 11.5 pt `.secondary` over that surface it was
            // reported as unreadable in the moment it appeared (issue #59).
            if let recheck {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    // Never a checkmark: the beat reports that Retreat asked,
                    // and a tick would read as an approval it cannot grant.
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(recheck.message)
                        .font(.system(size: 12.5, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
                .background(
                    DegradedStyle.tint.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .transition(.opacity)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: recheck)
        .padding(EdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16))
        .background(
            DegradedStyle.tint.opacity(DegradedStyle.surfaceOpacity),
            in: RoundedRectangle(cornerRadius: 11)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(DegradedStyle.tint.opacity(0.35), lineWidth: 1)
        )
    }
}
