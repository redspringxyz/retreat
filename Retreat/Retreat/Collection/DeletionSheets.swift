import RetreatCore
import RetreatStorage
import SwiftUI

/// Delete Group: classification only by default, with the unchecked opt-in that
/// also deletes the Websites belonging to no other Group (ADR 0003).
struct DeleteGroupSheet: View {
    @Binding var deletion: PendingGroupDeletion
    let onCancel: () -> Void
    let onDelete: () -> Void

    private var copy: GroupDeletionCopy { deletion.copy }

    var body: some View {
        DialogFrame(
            systemImage: "rectangle.stack.badge.minus",
            title: copy.title,
            message: copy.body(
                alsoDeletingExclusiveWebsites: deletion.alsoDeletesExclusiveWebsites
            ),
            confirmTitle: copy.confirmButtonTitle,
            onCancel: onCancel,
            onConfirm: onDelete
        ) {
            if let optInLabel = copy.optInLabel {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $deletion.alsoDeletesExclusiveWebsites) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(.init(optInLabel))
                                .font(.system(size: 12.5))
                            if let detail = copy.optInDetail {
                                Text(detail)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))

                if let footnote = copy.optInFootnote {
                    Text(footnote)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}

/// Remove Website, in both variants. The active-Scope variant is the load-
/// bearing one: the domain stays blocked until the End Time (ADR 0005).
struct DeleteWebsiteSheet: View {
    let copy: WebsiteDeletionCopy
    let onCancel: () -> Void
    let onDelete: () -> Void

    var body: some View {
        DialogFrame(
            systemImage: "globe.badge.chevron.backward",
            title: copy.title,
            message: copy.body,
            confirmTitle: copy.confirmButtonTitle,
            onCancel: onCancel,
            onConfirm: onDelete
        ) {
            if let warning = copy.warning {
                Text(.init(warning))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Amber, never red: nothing failed here (decision #2).
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
                    }
            }
        }
    }
}

/// The shared shape of Retreat's confirmations: an icon, a title, one honest
/// paragraph, whatever the specific decision needs, then Cancel and the action.
private struct DialogFrame<Content: View>: View {
    let systemImage: String
    let title: String
    let message: String
    let confirmTitle: String
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 20))
                    .foregroundStyle(Color.orange)
                    .frame(width: 42, height: 42)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.system(size: 14, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(message)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            content

            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle, action: onConfirm)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(EdgeInsets(top: 24, leading: 26, bottom: 22, trailing: 26))
        .frame(width: 460)
    }
}

// Previews and their sample data are debug-only; none of this ships.
#if DEBUG

#Preview("Delete Group") {
    @Previewable @State var deletion = PreviewDeletions.groupDeletion()
    DeleteGroupSheet(deletion: $deletion, onCancel: {}, onDelete: {})
}

#Preview("Remove Website — Idle") {
    DeleteWebsiteSheet(
        copy: WebsiteDeletionCopy(domain: Domain("reddit.com")!, activeScopeEndTime: nil),
        onCancel: {},
        onDelete: {}
    )
}

#Preview("Remove Website — in an active Scope") {
    DeleteWebsiteSheet(
        copy: WebsiteDeletionCopy(domain: Domain("reddit.com")!, activeScopeEndTime: "~4:30 PM"),
        onCancel: {},
        onDelete: {}
    )
}

/// Staged confirmations for previews only.
@MainActor
enum PreviewDeletions {
    static func groupDeletion() -> PendingGroupDeletion {
        let store = SampleCollection.populatedStore()
        guard let social = store.groups.first(where: { $0.name == "Social" }),
            let impact = try? store.deletionImpact(ofGroup: social.id)
        else {
            return PendingGroupDeletion(
                copy: GroupDeletionCopy(
                    impact: GroupDeletionImpact(
                        group: RetreatCore.Group(name: "Social"),
                        members: []
                    ),
                    allGroups: []
                )
            )
        }
        return PendingGroupDeletion(
            copy: GroupDeletionCopy(impact: impact, allGroups: store.groups)
        )
    }
}

#endif
