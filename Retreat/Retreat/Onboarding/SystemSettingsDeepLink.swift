import ServiceManagement

enum SystemSettingsDestination: String, Hashable, Sendable, CaseIterable {
    case loginItemsAndExtensions
}

@MainActor
protocol SystemSettingsOpening {
    func open(_ destination: SystemSettingsDestination)
}

/// The real opener.
@MainActor
struct WorkspaceSystemSettings: SystemSettingsOpening {
    nonisolated init() {}

    func open(_ destination: SystemSettingsDestination) {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// An opener that records instead of opening — what previews get, and what a
/// test asserts against.
@MainActor
final class RecordedSystemSettings: SystemSettingsOpening {
    private(set) var opened: [SystemSettingsDestination] = []

    init() {}

    func open(_ destination: SystemSettingsDestination) {
        opened.append(destination)
    }
}
