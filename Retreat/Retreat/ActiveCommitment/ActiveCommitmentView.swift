import RetreatCore
import RetreatIPC
import SwiftUI

/// The main window's centerpiece while a Commitment runs: time, what's
/// blocked, and two quiet ways to strengthen. Nothing else (ux-overhaul
/// wireframes).
///
/// Everything on it either **inspects** the Commitment or **strengthens** it.
/// There is no stop, pause, shorten, remove, exception or emergency-release
/// control here — and no disabled version of one either, because they do not
/// exist (ADR 0004). The buttons come from ``StrengthenVerb/allCases``, so
/// another cannot be added by editing a view.
struct ActiveCommitmentView: View {
    /// Healthy is calm green; Degraded is ``DegradedStyle`` and nothing else.
    private static let healthyTint = Color.green

    @Bindable var model: ActiveCommitmentModel

    var body: some View {
        VStack(spacing: 0) {
            // Degraded is a band above the time, led by plain language — the
            // countdown and the strengthen actions remain, because the
            // Commitment is unchanged and the UI shows that by staying calm.
            if let degraded = model.degradedPresentation {
                DegradedBanner(presentation: degraded)
                    .padding(EdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { DegradedSurface() }
                Divider()
            }

            header
        }
        .overlay(alignment: .bottom) { Divider() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.projectionMovedLater { projectionExplanation }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                HStack(spacing: 10) {
                    if !model.isDegraded {
                        Circle()
                            .fill(Self.healthyTint)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                    }

                    // Time is the headline (wireframes). The remaining
                    // duration is the firm number; the end beside it is the
                    // projection.
                    Text(model.remainingText)
                        .font(.title.bold())
                        .monospacedDigit()
                }

                HStack(spacing: 5) {
                    Text(model.remainingDetail ?? "")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    poweredOffInfo
                }

                Spacer(minLength: 12)

                ForEach(StrengthenVerb.allCases) { verb in
                    Button(verb.title) { model.present(verb) }
                        .accessibilityHint(verb.subtitle)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                "\(model.healthBadge). \(model.remainingSpoken)"
                    + (model.endTimeText.map { ", ends \($0)" } ?? "")
            )

            chips
        }
        .padding(EdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20))
        .frame(maxWidth: .infinity, alignment: .leading)
        // The wireframe's band: the brand forest as a quiet wash over the
        // window's own background — never a colour block, and the same
        // surface in light and dark.
        .background {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                RetreatBrand.forest.opacity(0.07)
            }
        }
    }

    /// The powered-off caveat, behind the one ⓘ (ADR 0015).
    private var poweredOffInfo: some View {
        Image(systemName: "info.circle")
            .font(.footnote)
            .foregroundStyle(.tertiary)
            .help(ProjectedEndTimeFormatter.poweredOffCaveat)
            .accessibilityLabel(ProjectedEndTimeFormatter.poweredOffCaveat)
    }

    /// The blocked list as chips, with "+2 more" riding inline at the end of
    /// the run (wireframes). This is the only place the user can see exactly
    /// what is unavailable — there are no block pages.
    private var chips: some View {
        FlowLayout(spacing: 5) {
            ForEach(model.visibleScopeDomains, id: \.name) { domain in
                Text(domain.name)
                    .font(.callout)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 2.5)
                    .background(RetreatBrand.forest.opacity(0.09), in: Capsule())
            }

            if model.hiddenScopeCount > 0 {
                Button(ActiveCommitmentCopy.moreDomains(model.hiddenScopeCount)) {
                    model.isShowingWholeScope = true
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.vertical, 2.5)
            } else if model.isShowingWholeScope {
                Button(ActiveCommitmentCopy.showLess) {
                    model.isShowingWholeScope = false
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.vertical, 2.5)
            }
        }
    }

    /// Shown once when a projection has moved later, so the change is explained
    /// rather than merely observed (ADR 0015, story 46).
    private var projectionExplanation: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.callout)
            VStack(alignment: .leading, spacing: 2) {
                Text(ActiveCommitmentCopy.projectionMovedLaterTitle)
                    .font(.callout.weight(.semibold))
                Text(ActiveCommitmentCopy.projectionMovedLaterBody)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(ActiveCommitmentCopy.dismissTitle, action: model.dismissProjectionExplanation)
                .buttonStyle(.link)
                .font(.callout)
        }
        .padding(EdgeInsets(top: 9, leading: 11, bottom: 9, trailing: 11))
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// The blocked list as a wrapping run of domain chips.
struct FlowingDomains: View {
    let domains: [Domain]

    var body: some View {
        // `Grid` would align columns that have nothing to do with each other;
        // a flow keeps the list reading like the list it is.
        FlowLayout(spacing: 5) {
            ForEach(domains, id: \.name) { domain in
                Text(domain.name)
                    .font(.callout)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 2.5)
                    .background(.quaternary.opacity(0.6), in: Capsule())
            }
        }
    }
}

/// A minimal wrapping layout — enough for domain chips, and nothing more.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = rows(for: subviews, within: width)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var y = bounds.minY
        for row in rows(for: subviews, within: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(for subviews: Subviews, within width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let projected = current.indices.isEmpty
                ? size.width
                : current.width + spacing + size.width
            if !current.indices.isEmpty, projected > width {
                rows.append(current)
                current = Row()
                current.indices = [index]
                current.width = size.width
                current.height = size.height
            } else {
                current.indices.append(index)
                current.width = projected
                current.height = max(current.height, size.height)
            }
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

#Preview("Active — healthy") {
    ActiveCommitmentView(model: SampleCollection.activeModel())
        .frame(width: 780)
}

#Preview("Active — whole list shown") {
    @Previewable @State var model = SampleCollection.activeModel(scopeSize: .large)
    ActiveCommitmentView(model: model)
        .frame(width: 780)
        .task { model.isShowingWholeScope = true }
}

#Preview("Active — end moved later after a shutdown") {
    ActiveCommitmentView(model: SampleCollection.activeModel(projectionMovedLater: true))
        .frame(width: 780)
}

#Preview("Active — Degraded, path unverified") {
    ActiveCommitmentView(
        model: SampleCollection.activeModel(health: .degraded, reason: .pathUnverified)
    )
    .frame(width: 780)
}

/// The one that must not claim any blocking is in effect (ADR 0018).
#Preview("Active — Degraded, failed open") {
    ActiveCommitmentView(
        model: SampleCollection.activeModel(health: .degraded, reason: .failedOpen)
    )
    .frame(width: 780)
}

#endif
