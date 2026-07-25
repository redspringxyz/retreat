import Foundation
import Testing

@testable import RetreatIPC

/// The code-signing check is a stub for issue #8, but a stub that silently
/// checks nothing would be worse than none: these tests hold the line that a
/// requirement Retreat configures is one the system can actually parse, and that
/// a broken one is refused rather than quietly ignored.
@Suite("The code-signing requirement seam fails loudly rather than silently")
struct CodeSigningRequirementTests {
    @Test("The provisional requirement for Retreat's own components parses")
    func officialRequirementIsWellFormed() {
        #expect(CodeSigningRequirement.official.isWellFormed)
        #expect(
            CodeSigningRequirement.official.text
                .contains(CodeSigningRequirement.officialTeamIdentifier)
        )
    }

    @Test("The requirement pins Apple's anchor, the team, and the bundle identifier")
    func requirementPinsAnchorTeamAndIdentifier() {
        let text = CodeSigningRequirement.retreatComponent(teamIdentifier: "ABCDE12345").text
        #expect(text.contains("anchor apple generic"))
        #expect(text.contains("ABCDE12345"))
        #expect(text.contains(RetreatDaemonService.appBundleIdentifier))
    }

    @Test("A malformed requirement is not well formed, so it cannot pass silently")
    func malformedRequirementIsRejected() {
        #expect(!CodeSigningRequirement(text: "anchor apple generic and (((").isWellFormed)
        #expect(!CodeSigningRequirement(text: "").isWellFormed)
    }
}
