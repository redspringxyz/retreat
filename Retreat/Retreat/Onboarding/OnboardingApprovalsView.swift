import SwiftUI

/// Step 2 — the macOS approval hand-off (ux-overhaul wireframes, Setup step 2).
///
/// The highest-friction moment in the product, and the whole design of it is
/// one sentence: **Retreat watches, the person acts.** Every row flips on macOS
/// granting an approval. There is no "I've done it" button anywhere, because a
/// person's assertion is not evidence, and a checklist that could be ticked by
/// hand would be a checklist that lies.
///
/// Recovery is progressive disclosure: "Approval not appearing?" expands the
/// relevant fix, rather than the fixes standing as always-on panels.
struct OnboardingApprovalsView: View {
    @Bindable var model: OnboardingModel

    @State private var isShowingHelp = false

    var body: some View {
        OnboardingStepLayout {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(OnboardingCopy.approvalsTitle)
                        .font(.title3.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Text(OnboardingCopy.approvalsSubtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 8) {
                    ForEach(model.rows) { row in
                        PrivilegedComponentRowView(row: row)
                    }
                    // The filter-content consent, as the row it always was in
                    // practice: the third thing macOS asks, watched like the
                    // other two and last in the order it can arrive in.
                    FilterConsentRowView(row: model.consentRow)
                }

                if model.isShowingAllApproved {
                    // The brief beat before advancing, so the step doesn't
                    // vanish while someone is still in System Settings.
                    Label(OnboardingCopy.allApproved, systemImage: "checkmark")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Palette.active)
                } else {
                    OnboardingNote {
                        Text(model.consentObstacle.map(OnboardingCopy.cause) ?? OnboardingCopy.filterAlertNote)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    help
                }
            }
        } footer: {
            HStack {
                DiagnosticsButton(model: model)
                if model.hasCompletedSetup { Button("Back", action: model.close) }
                Spacer(minLength: 8)
                if model.isShowingAllApproved {
                    if model.reviewingApprovals {
                        Button("Check Again", action: model.continueToTest)
                            .buttonStyle(.borderedProminent)
                    }
                } else if model.offersConsentRetry {
                    Button(OnboardingCopy.consentAskAgain, action: model.askForFilterConsentAgain)
                        .disabled(model.isAskingForConsent)
                } else if model.recovery == nil {
                    Button("Try Again", action: model.tryApprovalsAgain)
                    if model.offersSystemSettings {
                        Button(OnboardingCopy.openSystemSettings, action: model.openSystemSettings)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
    }

    /// The one handle in front of the recovery help. When a component is stuck
    /// the expanded help is its specific fix; otherwise it says where the
    /// approvals live and that waiting is normal.
    @ViewBuilder
    private var help: some View {
        if model.recovery == nil {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { isShowingHelp.toggle() }
            } label: {
                Text(OnboardingCopy.approvalHelp)
                    .font(.callout)
            }
            .buttonStyle(.link)
        }

        if isShowingHelp || model.recovery != nil {
            if let recovery = model.recovery {
                PrivilegedComponentRecoveryView(
                    recovery: recovery,
                    recheck: model.recheck,
                    onOpenSettings: model.openSystemSettings,
                    onTryAgain: model.tryApprovalsAgain
                )
            } else if model.offersConsentRetry {
                // The one wait with no System Settings switch behind it: a
                // Don't Allow leaves the row waiting on an alert that is gone,
                // and asking macOS to show it again is the whole fix.
                OnboardingNote {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(OnboardingCopy.consentHelp)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("You can also check Retreat in System Settings ▸ Network ▸ VPN & Filters.")
                    }
                }
            } else {
                OnboardingNote {
                    Text(OnboardingCopy.approvalHelpWaiting())
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// The consent row, drawn with the same marks and surfaces as the component
/// rows so the checklist reads as one list.
struct FilterConsentRowView: View {
    let row: FilterConsentRow

    var body: some View {
        OnboardingChecklistRowSurface(
            mark: row.mark,
            label: row.label,
            detail: row.detail,
            hint: nil,
            accessibilityLabel: row.accessibilityLabel
        )
    }
}

/// One component row, rendered on the shared checklist surface.
struct PrivilegedComponentRowView: View {
    let row: PrivilegedComponentRow

    var body: some View {
        OnboardingChecklistRowSurface(
            mark: row.approval,
            label: row.label,
            detail: row.detail,
            // The where-to-look, on the waiting row itself: the first
            // recorded walkthrough never opened "Approval not appearing?"
            // and spent its time scrolling System Settings instead.
            hint: row.locationHint(),
            accessibilityLabel: row.accessibilityLabel
        )
    }
}

/// One checklist row's chrome: a state mark, what the row is about, and where
/// it currently stands. Shared by the component rows and the consent row so
/// the three read as one list.
struct OnboardingChecklistRowSurface: View {
    /// Which of the shared checklist states the row is in — drives the mark
    /// and the border, so a third kind of row cannot invent a fourth look.
    let mark: PrivilegedComponentApproval

    let label: String
    let detail: String
    let hint: String?
    let accessibilityLabel: String

    var body: some View {
        HStack(spacing: 12) {
            markView
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .fontWeight(.semibold)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let hint {
                    Text(hint)
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 1)
                }
            }

            Spacer(minLength: 8)
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            // The row that is waiting on macOS wears the forest border, the
            // same emphasis the screens give the approval in flight.
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    mark == .waiting ? Palette.accent : Palette.line,
                    lineWidth: 1
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    /// Shape as well as colour, so the states are legible without it — the
    /// same rule the Degraded treatment keeps.
    @ViewBuilder
    private var markView: some View {
        switch mark {
        case .approved:
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.white, Palette.active)
        case .waiting:
            // The forest ring-and-dot for "waiting" — the same mark the rest
            // of the app uses (screens.html, Setup approvals).
            Circle()
                .strokeBorder(Palette.accent, lineWidth: 2)
                .overlay(Circle().fill(Palette.accent).padding(5))
        case .notRequested:
            Circle().strokeBorder(.tertiary, lineWidth: 1.5)
        case .needsRecovery:
            Image(systemName: "exclamationmark.circle")
                .font(.title3)
                .foregroundStyle(DegradedStyle.tint)
        }
    }
}

/// The denied/stuck recovery help: the likely cause, the numbered fix, a deep
/// link to the exact pane, and a Try again that is a convenience rather than
/// the mechanism — detection never stopped.
///
/// Ochre, never red, and no "skip" beside it. Nothing here has gone wrong with
/// the user's Mac; an approval has not been granted yet, and the panel's job is
/// to say how to grant it.
struct PrivilegedComponentRecoveryView: View {
    let recovery: PrivilegedComponentRecovery

    /// What the last "Try again" found, while it is still worth saying.
    var recheck: ApprovalsRecheck?

    let onOpenSettings: () -> Void
    let onTryAgain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(recovery.heading)
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: false, vertical: true)
                Text(recovery.body)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(recovery.stepsHeading)
                    .font(.callout.weight(.semibold))
                ForEach(Array(recovery.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1).")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Text(step)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack(spacing: 10) {
                if let openTitle = recovery.openTitle {
                    Button(openTitle, action: onOpenSettings)
                }
                Button(recovery.tryAgainTitle, action: onTryAgain)
                Spacer(minLength: 0)
            }

            // The acknowledgment sits under the button that earned it, and
            // fades on its own. Pressing Try again and seeing nothing at all
            // was how this button came to read as broken (issue #55); drawn
            // full-contrast because 11.5 pt `.secondary` over this surface was
            // reported unreadable (issue #59).
            if let recheck {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    // Never a checkmark: the beat reports that Retreat asked,
                    // and a tick would read as an approval it cannot grant.
                    Image(systemName: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                    Text(recheck.message)
                        .font(.callout.weight(.medium))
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
        .padding(EdgeInsets(top: 13, leading: 14, bottom: 13, trailing: 14))
        .background(Palette.ochreWash, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Palette.ochreLine, lineWidth: 1)
        )
    }
}
