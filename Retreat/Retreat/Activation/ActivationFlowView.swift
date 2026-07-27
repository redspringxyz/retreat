import RetreatCore
import RetreatIPC
import RetreatStorage
import SwiftUI

/// The activation flow, presented as a sheet off the main window: two screens
/// for two decisions — Choose, then Review and begin (ux-overhaul wireframes).
///
/// The flow is a sheet rather than something inline because activation is
/// irreversible: the user should be somewhere on purpose, with only one path
/// forward and one way out (ADR 0004). The weight comes from the unhurried
/// flow and the full review — not from stacked warnings or an input trick.
struct ActivationFlowView: View {
    @Bindable var model: ActivationFlowModel

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider()

            switch model.step {
            case .choose:
                ChooseCommitmentView(model: model)
            case .review:
                ReviewCommitmentView(model: model, refusal: nil)
            case .refused(let refusal):
                // The refusal is the review screen wearing its refused state —
                // same facts, Try Again in place of Begin. No separate screen.
                ReviewCommitmentView(model: model, refusal: refusal)
            }
        }
        // Content-sized: fixed width, the height is the screen's.
        .frame(width: 540)
    }

    private var titleBar: some View {
        Text(ActivationCopy.windowTitle)
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
    }
}

extension View {
    /// Keeps the enforcement readiness answer current while a screen that
    /// depends on it is on screen.
    ///
    /// Activation rests on evidence, and evidence goes stale. Polling for
    /// staleness — rather than checking once on appear — means a user who
    /// leaves the review open over lunch comes back to a re-established check
    /// or an honest refusal, never to a live control backed by a
    /// ten-minute-old answer.
    ///
    /// The tick is a second; the *check* still only runs when the last answer
    /// has aged past ``ReadinessResult/maximumAge``, so the underlying probe
    /// sees at most one call every two minutes.
    func keepingEnforcementReadinessCurrent(_ model: ActivationFlowModel) -> some View {
        task {
            while !Task.isCancelled {
                await model.refreshReadinessIfStale()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// A wrapping row of domain chips (wireframes: the review's blocked list).
struct DomainChips: View {
    let domains: [Domain]

    var body: some View {
        ChipFlowLayout(spacing: 5) {
            ForEach(domains, id: \.self) { domain in
                Text(domain.name)
                    .font(.callout)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 2.5)
                    .background(.quaternary.opacity(0.6), in: Capsule())
            }
        }
    }
}

/// A minimal left-to-right wrapping layout for chips.
struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? x, height: y + rowHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

@MainActor
private enum ActivationPreviewFixtures {
    static func model(
        readiness: EnforcementReadiness = .ready,
        activationFailure: DaemonError? = nil
    ) -> ActivationFlowModel {
        let store = SampleCollection.populatedStore()
        return ActivationFlowModel(
            websites: store.websites,
            groups: store.groups,
            authority: StubCommitmentAuthorityClient(activationFailure: activationFailure),
            readinessChecker: StubEnforcementReadinessChecker(readiness: readiness)
        )
    }

    static func chooseAllWebsites(_ model: ActivationFlowModel) {
        model.selectionDraft.chooseAllWebsites()
    }
}

#Preview("Screen 1 — Choose") {
    ActivationFlowView(model: ActivationPreviewFixtures.model())
}

#Preview("Screen 1 — All websites chosen") {
    @Previewable @State var model = ActivationPreviewFixtures.model()
    ActivationFlowView(model: model)
        .task { ActivationPreviewFixtures.chooseAllWebsites(model) }
}

#Preview("Screen 2 — Review and begin") {
    @Previewable @State var model = ActivationPreviewFixtures.model()
    ActivationFlowView(model: model)
        .task {
            ActivationPreviewFixtures.chooseAllWebsites(model)
            await model.continueToReview()
        }
}

#Preview("Screen 2 — Refused") {
    @Previewable @State var model = ActivationPreviewFixtures.model(
        readiness: .notReady(.filterNotResponding)
    )
    ActivationFlowView(model: model)
        .task {
            ActivationPreviewFixtures.chooseAllWebsites(model)
            await model.continueToReview()
        }
}

#endif
