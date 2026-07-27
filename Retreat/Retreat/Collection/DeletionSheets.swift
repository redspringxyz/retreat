import RetreatCore
import RetreatStorage
import SwiftUI

/// Delete Group: label only by default, with the unchecked opt-in that also
/// deletes the websites belonging to no other group (ADR 0003). Standard
/// dialog chrome, content-sized — no orange icon, because nothing here is an
/// error (ux-overhaul wireframes, Dialogs).
struct DeleteGroupSheet: View {
    @Binding var deletion: PendingGroupDeletion
    let onCancel: () -> Void
    let onDelete: () -> Void

    private var copy: GroupDeletionCopy { deletion.copy }

    var body: some View {
        DialogFrame(
            title: copy.title,
            message: copy.body(
                alsoDeletingExclusiveWebsites: deletion.alsoDeletesExclusiveWebsites
            ),
            confirmTitle: copy.confirmButtonTitle,
            onCancel: onCancel,
            onConfirm: onDelete
        ) {
            if let optInLabel = copy.optInLabel {
                Toggle(isOn: $deletion.alsoDeletesExclusiveWebsites) {
                    Text(optInLabel)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.checkbox)
            }
        }
    }
}

/// Remove-while-blocked — the one removal that asks. The domain stays blocked
/// until the end, and the dialog's job is that one bolded clause (ADR 0005).
struct DeleteWebsiteSheet: View {
    let copy: WebsiteDeletionCopy
    let onCancel: () -> Void
    let onDelete: () -> Void

    var body: some View {
        DialogFrame(
            title: copy.title,
            message: copy.body,
            confirmTitle: copy.confirmButtonTitle,
            onCancel: onCancel,
            onConfirm: onDelete
        ) {
            EmptyView()
        }
    }
}

/// The shared shape of Retreat's confirmations: a title, one honest sentence,
/// whatever the specific decision needs, then Cancel and the action.
private struct DialogFrame<Content: View>: View {
    let title: String
    let message: String
    let confirmTitle: String
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        // One chrome for every dialog (screens.html, Dialogs): the body on the
        // content surface, the buttons on a chrome footer bar.
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(.init(message))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                content
            }
            .padding(EdgeInsets(top: 18, leading: 20, bottom: 16, trailing: 20))
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().paletteLine()

            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(EdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20))
            .background(Palette.chrome)
        }
        .frame(width: 360)
        .background(Palette.content)
    }
}

// Previews and their sample data are debug-only; none of this ships.
#if DEBUG

#Preview("Delete Group") {
    @Previewable @State var deletion = PreviewDeletions.groupDeletion()
    DeleteGroupSheet(deletion: $deletion, onCancel: {}, onDelete: {})
}

#Preview("Remove website — while blocked") {
    DeleteWebsiteSheet(
        copy: WebsiteDeletionCopy(
            domain: Domain("reddit.com")!,
            activeScopeEndTime: "around 4:30 PM"
        ),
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
                    )
                )
            )
        }
        return PendingGroupDeletion(
            copy: GroupDeletionCopy(impact: impact)
        )
    }
}

#endif
