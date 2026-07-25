import RetreatCore
import RetreatStorage
import SwiftUI

/// The confirmation that makes normalization visible (ADR 0002, stories 5–6).
///
/// Two shapes, both of which show the domain that will actually be saved before
/// anything is saved: a transformation to confirm, or a choice between an
/// intentional narrower subdomain and its registrable domain.
struct AddWebsiteSheet: View {
    @Binding var addition: PendingWebsiteAddition
    let onCancel: () -> Void
    let onAdd: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Add a Website")
                .font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(.quaternary.opacity(0.4))

            VStack(alignment: .leading, spacing: 0) {
                if addition.offersSubdomainChoice {
                    subdomainChoice
                } else {
                    normalizationResult
                }

                if addition.resolvedDomainIsAlreadyInCollection {
                    alreadyInCollectionNotice
                }

                HStack(spacing: 10) {
                    Spacer()
                    Button("Cancel", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                    Button("Add Website", action: onAdd)
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 20)
            }
            .padding(EdgeInsets(top: 22, leading: 24, bottom: 20, trailing: 24))
        }
        .frame(width: 460)
    }

    // MARK: - Shape 1: a transformation to see

    @ViewBuilder
    private var normalizationResult: some View {
        if !addition.inputIsUnchanged {
            Text(addition.inputHeading)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text(addition.input)
                .font(.system(size: 12.5, design: .monospaced))
                .strikethrough()
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
                .padding(.top, 4)
                .padding(.bottom, 16)
        }

        Text("Will be saved as")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)

        savedDomainCard(addition.resolvedDomain)
            .padding(.top, 6)

        explanation
            .padding(.top, 12)
    }

    // MARK: - Shape 2: a choice to make

    @ViewBuilder
    private var subdomainChoice: some View {
        Text(addition.inputHeading)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        Text(addition.input)
            .font(.system(size: 14, weight: .semibold, design: .monospaced))
            .textSelection(.enabled)
            .padding(.top, 4)
            .padding(.bottom, 18)

        Text("That’s a subdomain. Which do you mean?")
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.bottom, 10)

        VStack(spacing: 8) {
            candidateRow(.registrableDomain, domain: addition.registrableCandidate)
            if let narrow = addition.narrowCandidate {
                candidateRow(.narrowerSubdomain, domain: narrow)
            }
        }

        // A subdomain input can also carry URL trappings. Those removals are
        // part of the same transformation and must be shown here too, not only
        // in the no-choice shape (ADR 0002).
        explanation
            .padding(.top, 12)
    }

    /// What normalization did, and what the result covers.
    private var explanation: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(addition.summary.sentences, id: \.self) { sentence in
                Text(.init(sentence))
            }
            Text(.init(addition.matchingSentence))
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 7))
    }

    private func candidateRow(_ choice: SubdomainChoice, domain: Domain) -> some View {
        let isSelected = addition.choice == choice
        return Button {
            addition.choice = choice
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "largecircle.filled.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(domain.name)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        if addition.isAlreadyInCollection(domain) {
                            Text("already added")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(addition.candidateDetail(for: choice))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.clear)
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color.secondary.opacity(0.35),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func savedDomainCard(_ domain: Domain) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "globe")
                .foregroundStyle(Color.accentColor)
            Text(domain.name)
                .font(.system(size: 17, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(EdgeInsets(top: 13, leading: 15, bottom: 13, trailing: 15))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
    }

    private var alreadyInCollectionNotice: some View {
        Label(
            "\(addition.resolvedDomain.name) is already in your collection — adding it again "
                + "just selects it.",
            systemImage: "checkmark.circle"
        )
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 12)
    }
}

// Previews and their sample data are debug-only; none of this ships.
#if DEBUG

#Preview("Visible normalization") {
    @Previewable @State var addition = PreviewAdditions.pastedURL
    AddWebsiteSheet(addition: $addition, onCancel: {}, onAdd: {})
}

#Preview("Intentional subdomain") {
    @Previewable @State var addition = PreviewAdditions.subdomain
    AddWebsiteSheet(addition: $addition, onCancel: {}, onAdd: {})
}

/// Staged additions for previews only.
enum PreviewAdditions {
    static var pastedURL: PendingWebsiteAddition { make("https://www.reddit.com/r/all") }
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
