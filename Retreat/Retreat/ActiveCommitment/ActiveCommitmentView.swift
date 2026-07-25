import RetreatCore
import RetreatIPC
import SwiftUI

/// The main window's centerpiece while a Commitment runs (ui-spec §9).
///
/// Everything on it either **inspects** the Commitment or **strengthens** it.
/// There is no stop, pause, shorten, remove, exception or emergency-release
/// control here — and no disabled version of one either, because they do not
/// exist (ADR 0004). The three buttons at the bottom come from
/// ``StrengthenVerb/allCases``, so a fourth cannot be added by editing a view.
struct ActiveCommitmentView: View {
    /// Healthy is calm green; Degraded is ``DegradedStyle`` and nothing else.
    private static let healthyTint = Color.green

    @Bindable var model: ActiveCommitmentModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            healthRow
            if model.projectionMovedLater { projectionExplanation }
            facts
            scope
            strengthen
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 18))
        .background {
            // Degraded replaces the healthy presentation rather than annotating
            // it: amber and hatched, never red, never a subtle badge on an
            // otherwise-calm card (ui-spec §11, App Map decision #2).
            if model.isDegraded {
                DegradedSurface()
            } else {
                Self.healthyTint.opacity(0.08)
            }
        }
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: - Health

    @ViewBuilder
    private var healthRow: some View {
        if let degraded = model.degradedPresentation {
            // The same facts as healthy — remaining, projection, Scope, and all
            // three strengthen verbs — presented honestly instead of hidden.
            DegradedBanner(presentation: degraded, showsStatus: false)
        } else {
            HStack(spacing: 8) {
                Circle()
                    .fill(Self.healthyTint)
                    .frame(width: 9, height: 9)
                Text(model.healthBadge)
                    .font(.system(size: 13, weight: .bold))
                Text(model.healthDetail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(model.healthBadge). \(model.healthDetail)")
        }
    }

    // MARK: - The facts

    private var facts: some View {
        HStack(alignment: .top, spacing: 26) {
            fact(ActiveCommitmentCopy.remainingHeading) {
                Text(model.remainingText)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .accessibilityLabel(model.remainingSpoken)
            }

            fact(ActiveCommitmentCopy.endTimeHeading, showsPoweredOffCaveat: true) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.endTimeText ?? "")
                        .font(.system(size: 16, weight: .semibold))
                    Text(ProjectedEndTimeFormatter.projectedQualifier)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }

            fact(ActiveCommitmentCopy.startedHeading) {
                Text(model.startedText ?? "")
                    .font(.system(size: 13))
            }

            fact(ActiveCommitmentCopy.boundaryHeading) {
                Text(model.boundaryText ?? "")
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Degraded adds one fact and takes none away: what the recovery loop
            // is doing. It is a status, not a control (Hard States wireframe D1).
            if let degraded = model.degradedPresentation {
                fact(degraded.statusHeading) {
                    Text(degraded.statusValue)
                        .font(.system(size: 13))
                }
            }

            Spacer(minLength: 0)
        }
    }

    private func fact(
        _ heading: String,
        showsPoweredOffCaveat: Bool = false,
        @ViewBuilder value: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                SectionHeading(heading)
                if showsPoweredOffCaveat {
                    // The info affordance behind every projected End Time
                    // (App Map decision #3).
                    Image(systemName: "info.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .help(ProjectedEndTimeFormatter.poweredOffCaveat)
                        .accessibilityLabel(ProjectedEndTimeFormatter.poweredOffCaveat)
                }
            }
            value()
        }
    }

    /// Shown once when a projection has moved later, so the change is explained
    /// rather than merely observed (ADR 0015, story 46).
    private var projectionExplanation: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(ActiveCommitmentCopy.projectionMovedLaterTitle)
                    .font(.system(size: 12, weight: .semibold))
                Text(ActiveCommitmentCopy.projectionMovedLaterBody)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(ActiveCommitmentCopy.dismissTitle, action: model.dismissProjectionExplanation)
                .buttonStyle(.link)
                .font(.system(size: 11.5))
        }
        .padding(EdgeInsets(top: 9, leading: 11, bottom: 9, trailing: 11))
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Scope

    private var scope: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SectionHeading(model.scopeHeading)
                Text(counted(model.scopeDomains.count, "Website", "Websites"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }

            // A wrapping list rather than a scroller: the Scope is meant to be
            // read, and it is the only place the user can see exactly what is
            // unavailable (ui-spec §4 — there are no block pages).
            FlowingDomains(domains: model.visibleScopeDomains)

            if model.hiddenScopeCount > 0 || model.isShowingWholeScope {
                Button(
                    model.isShowingWholeScope
                        ? ActiveCommitmentCopy.scopeShowLess
                        : ActiveCommitmentCopy.scopeShowAll
                ) {
                    model.isShowingWholeScope.toggle()
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
            }
        }
    }

    // MARK: - Strengthen

    private var strengthen: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Said out loud while Degraded: the Commitment can still be made
            // stricter. Degraded takes nothing away (ADR 0004, ui-spec §11).
            SectionHeading(
                model.isDegraded
                    ? DegradedCopy.strengthenStillAvailable
                    : ActiveCommitmentCopy.strengthenHeading
            )
            Text(ActiveCommitmentCopy.strengthenSubtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 9) {
                // Built from the verb list itself: the surface cannot offer an
                // action the model does not have (ADR 0004).
                ForEach(StrengthenVerb.allCases) { verb in
                    Button {
                        model.present(verb)
                    } label: {
                        Label(verb.title, systemImage: verb.systemImage)
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .accessibilityHint(verb.subtitle)
                }
            }
        }
    }
}

/// The small uppercase label above a block of facts. One definition, so the
/// status card and the strengthen dialogs cannot drift apart on it.
struct SectionHeading: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .kerning(0.7)
            .foregroundStyle(.tertiary)
    }
}

/// The Scope as a wrapping run of domain chips.
struct FlowingDomains: View {
    let domains: [Domain]

    var body: some View {
        // `Grid` would align columns that have nothing to do with each other;
        // a flow keeps the list reading like the list it is.
        FlowLayout(spacing: 6) {
            ForEach(domains, id: \.name) { domain in
                Text(domain.name)
                    .font(.system(size: 11.5, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.5), in: Capsule())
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

#Preview("Status card — healthy") {
    ActiveCommitmentView(model: SampleCollection.activeModel())
        .frame(width: 780)
}

#Preview("Status card — whole Scope shown") {
    @Previewable @State var model = SampleCollection.activeModel(scopeSize: .large)
    ActiveCommitmentView(model: model)
        .frame(width: 780)
        .task { model.isShowingWholeScope = true }
}

#Preview("Status card — End Time moved later after a shutdown") {
    ActiveCommitmentView(model: SampleCollection.activeModel(projectionMovedLater: true))
        .frame(width: 780)
}

#Preview("Status card — at the 24-hour boundary") {
    ActiveCommitmentView(model: SampleCollection.activeModel(atActivationBoundary: true))
        .frame(width: 780)
}

#Preview("Status card — Degraded, path unverified") {
    ActiveCommitmentView(
        model: SampleCollection.activeModel(health: .degraded, reason: .pathUnverified)
    )
    .frame(width: 780)
}

#Preview("Status card — Degraded, recovering from corruption") {
    ActiveCommitmentView(
        model: SampleCollection.activeModel(
            health: .degraded,
            reason: .recoveringFromCorruption
        )
    )
    .frame(width: 780)
}

/// The one that must not claim any blocking is in effect (ADR 0018).
#Preview("Status card — Degraded, failed open") {
    ActiveCommitmentView(
        model: SampleCollection.activeModel(health: .degraded, reason: .failedOpen)
    )
    .frame(width: 780)
}

#endif
