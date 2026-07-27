import RetreatCore
import RetreatStorage
import SwiftUI

/// The subdomain question — the only add that asks (ux-overhaul wireframes).
///
/// A small popover anchored to the add field, not a full sheet: two radio
/// choices, five lines of text total. Every other input saves directly; this
/// one is a real question because Retreat never silently broadens or narrows
/// what was typed (ADR 0002, stories 5–6).
struct SubdomainQuestionView: View {
    @Binding var addition: PendingWebsiteAddition
    let onCancel: () -> Void
    let onAdd: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(.init(addition.questionTitle))
                .fixedSize(horizontal: false, vertical: true)

            Picker(selection: $addition.choice) {
                candidateLabel(.registrableDomain, domain: addition.registrableCandidate)
                    .tag(SubdomainChoice.registrableDomain)
                if let narrow = addition.narrowCandidate {
                    candidateLabel(.narrowerSubdomain, domain: narrow)
                        .tag(SubdomainChoice.narrowerSubdomain)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: onAdd)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private func candidateLabel(_ choice: SubdomainChoice, domain: Domain) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(domain.name)
                    .fontWeight(.semibold)
                if addition.isAlreadyInCollection(domain) {
                    Text("already added")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Text(addition.candidateDetail(for: choice))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }
}

// Previews and their sample data are debug-only; none of this ships.
#if DEBUG

#Preview("The subdomain question") {
    @Previewable @State var addition = PreviewAdditions.subdomain
    SubdomainQuestionView(addition: $addition, onCancel: {}, onAdd: {})
}

/// Staged additions for previews only.
enum PreviewAdditions {
    static var subdomain: PendingWebsiteAddition { make("old.reddit.com") }

    private static func make(_ input: String) -> PendingWebsiteAddition {
        PendingWebsiteAddition(
            input: input,
            normalization: (try? DomainNormalizer().normalize(input))
                ?? .alreadyRegistrable(Domain("example.com")!),
            existingDomains: []
        )
    }
}

#endif
