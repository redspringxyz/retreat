import Foundation
import Security
import Testing

@testable import RetreatIPC

/// The code-signing check is a stub for issue #8, but a stub that silently
/// checks nothing would be worse than none: these tests hold the line that a
/// requirement Retreat configures is one the system can actually parse, and that
/// a broken one is refused rather than quietly ignored.
///
/// Parsing alone is not enough, and issue #77 is the proof: a requirement whose
/// identifier clause used a wildcard parsed perfectly and matched *nothing*, so
/// every release build rejected its own daemon. The suite below therefore also
/// evaluates requirements against a real signature on disk — see
/// ``CodeSigningRequirementTests/theShapeMatchesTheSignatureItDescribes()``.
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

    @Test("The requirement pins Apple's anchor, the team, and every component identifier")
    func requirementPinsAnchorTeamAndIdentifiers() {
        let text = CodeSigningRequirement.retreatComponent(teamIdentifier: "ABCDE12345").text
        #expect(text.contains("anchor apple generic"))
        #expect(text.contains("ABCDE12345"))
        for identifier in RetreatDaemonService.componentSigningIdentifiers {
            #expect(text.contains(#"identifier "\#(identifier)""#))
        }
    }

    /// The regression guard for issue #77. `identifier` is an exact match in
    /// Apple's requirement language; a trailing `*` is not a wildcard, it is
    /// part of the string being matched, and no Retreat binary carries it.
    @Test("No identifier clause carries a wildcard, which would match nothing")
    func requirementUsesNoWildcardIdentifier() {
        #expect(!CodeSigningRequirement.official.text.contains("*"))
    }

    @Test("A malformed requirement is not well formed, so it cannot pass silently")
    func malformedRequirementIsRejected() {
        #expect(!CodeSigningRequirement(text: "anchor apple generic and (((").isWellFormed)
        #expect(!CodeSigningRequirement(text: "").isWellFormed)
    }

    /// An identifier list that constrains nothing must not quietly become a
    /// requirement that accepts anything this team signs.
    @Test("An empty identifier list is refused rather than silently unconstrained")
    func emptyIdentifierListIsRefused() {
        let requirement = CodeSigningRequirement.retreatComponent(
            teamIdentifier: "ABCDE12345",
            identifiers: []
        )
        #expect(!requirement.isWellFormed)
    }

    // MARK: - Evaluated against a real signature

    /// The test issue #77 wishes had existed: build the requirement the same way
    /// ``CodeSigningRequirement/official`` is built, but from the team and
    /// identifier a genuinely signed binary on this machine actually carries,
    /// and check that the system says it matches.
    ///
    /// This proves the *construction* — anchor, team clause, and identifier
    /// disjunction — describes real signatures. The wildcard form could not have
    /// survived it. `swift test` runs unsigned, so the signed binary has to come
    /// from the system; the decoy identifier alongside the real one shows the
    /// disjunction picks a component out of a list rather than passing by
    /// accident.
    @Test(
        "The requirement's shape matches the real signature it is built to describe",
        signedBinaryIsPresent
    )
    func theShapeMatchesTheSignatureItDescribes() throws {
        let signature = try signatureWithTeamClause()
        let requirement = CodeSigningRequirement.retreatComponent(
            teamIdentifier: signature.leafOrganizationalUnit,
            identifiers: ["com.example.absent.decoy", signature.identifier]
        )

        #expect(try evaluate(requirement, against: signature.path))
    }

    /// The other half: the identifier clause has to *constrain*. Same real team,
    /// identifiers that binary does not carry — the system must say no.
    @Test(
        "The identifier clause rejects a signature whose identifier is not listed",
        signedBinaryIsPresent
    )
    func theIdentifierClauseConstrains() throws {
        let signature = try signatureWithTeamClause()
        let requirement = CodeSigningRequirement.retreatComponent(
            teamIdentifier: signature.leafOrganizationalUnit,
            identifiers: ["com.example.absent.decoy"]
        )

        #expect(try !evaluate(requirement, against: signature.path))
    }

    /// Retreat's own requirement names Retreat's team. Apple's own code is
    /// signed by Apple, so it must fail — the team clause is load-bearing.
    @Test(
        "The official requirement rejects code signed by another team",
        signedBinaryIsPresent
    )
    func officialRequirementRejectsAnotherTeamsCode() throws {
        #expect(try !evaluate(.official, against: appleSignedBinaryPath))
    }
}

/// A platform binary suitable for the negative test even without a subject OU.
private let appleSignedBinaryPath = "/bin/ls"

/// Skips — with a stated reason rather than a silent pass — when that binary is
/// not on this machine. Nothing about the requirement can be evaluated without a
/// real signature to evaluate it against.
private let signedBinaryIsPresent: ConditionTrait = .enabled(
    if: FileManager.default.fileExists(atPath: appleSignedBinaryPath),
    "no signed binary at \(appleSignedBinaryPath) to evaluate the requirement against"
)

/// The facts a requirement is built from, read back off a real signature.
private struct RealSignature {
    var path: String
    var identifier: String
    var leafOrganizationalUnit: String
}

/// Some platform certificates omit the OU. A compiler from the selected
/// developer tools can provide a signed fixture in that case. Require a
/// real match for the team clause before testing the identifier clause.
private func signatureWithTeamClause() throws -> RealSignature {
    let developer = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
        ?? "/Applications/Xcode.app/Contents/Developer"
    let tools = developer + "/Toolchains/XcodeDefault.xctoolchain/usr/bin"
    let paths = [appleSignedBinaryPath, tools + "/swift-frontend", tools + "/clang", developer + "/usr/bin/xcodebuild"]
    for path in paths where FileManager.default.fileExists(atPath: path) {
        if let signature = try realSignature(atPath: path) { return signature }
    }
    throw FixtureError.noSigningCertificateWithOrganizationalUnit
}

private enum FixtureError: Error {
    case noSigningCertificateWithOrganizationalUnit
}

private func staticCode(atPath path: String) throws -> SecStaticCode {
    var code: SecStaticCode?
    let status = SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code)
    try #require(status == errSecSuccess, "SecStaticCodeCreateWithPath(\(path)) failed: \(status)")
    return try #require(code)
}

/// Reads the signing identifier and the leaf certificate's organisational unit
/// (which is where the team identifier lives) off signed code on disk.
private func realSignature(atPath path: String) throws -> RealSignature? {
    let code = try staticCode(atPath: path)
    var information: CFDictionary?
    let status = SecCodeCopySigningInformation(
        code,
        SecCSFlags(rawValue: kSecCSSigningInformation),
        &information
    )
    try #require(status == errSecSuccess, "SecCodeCopySigningInformation failed: \(status)")
    let dictionary = try #require(information as? [String: Any])

    let identifier = try #require(dictionary[kSecCodeInfoIdentifier as String] as? String)
    let certificates = try #require(
        dictionary[kSecCodeInfoCertificates as String] as? [SecCertificate]
    )
    let leaf = try #require(certificates.first)

    let units = try subjectValues(of: leaf)
    for unit in units where !unit.contains("\"") && !unit.contains("\\") {
        let team = CodeSigningRequirement(text: #"anchor apple generic and certificate leaf[subject.OU] = "\#(unit)""#)
        if try evaluate(team, against: path) {
            return RealSignature(path: path, identifier: identifier, leafOrganizationalUnit: unit)
        }
    }
    return nil
}

/// Security's display labels vary. Ask the requirement evaluator which
/// subject value is the OU instead of relying on a localized label.
private func subjectValues(of certificate: SecCertificate) throws -> [String] {
    let values = SecCertificateCopyValues(
        certificate,
        [kSecOIDX509V1SubjectName] as CFArray,
        nil
    ) as? [String: Any]
    let subject = try #require(
        values?[kSecOIDX509V1SubjectName as String] as? [String: Any],
        "certificate has no subject name"
    )
    let attributes = try #require(subject["value"] as? [[String: Any]])
    return attributes.compactMap { $0["value"] as? String }
}

/// Asks the system — not the parser — whether signed code on disk satisfies a
/// requirement, the same judgement `codesign --verify -R` makes.
private func evaluate(
    _ requirement: CodeSigningRequirement,
    against path: String
) throws -> Bool {
    var parsed: SecRequirement?
    let parseStatus = SecRequirementCreateWithString(requirement.text as CFString, [], &parsed)
    try #require(
        parseStatus == errSecSuccess,
        "requirement does not parse (\(parseStatus)): \(requirement.text)"
    )
    let code = try staticCode(atPath: path)
    return SecStaticCodeCheckValidity(code, [], parsed) == errSecSuccess
}
