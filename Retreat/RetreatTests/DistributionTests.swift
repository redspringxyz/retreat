import Foundation
import RetreatIPC
import Testing

@testable import Retreat

/// The distribution audit (ticket 0016, ADR 0008, stories 88–89, 94).
///
/// Almost everything about signing needs a certificate, an Apple account and a
/// physical Mac, and lives on the manual checklist in `docs/distribution.md`.
/// **This is the part a machine can check**, and it is the part that rots
/// quietly: identifiers that drift apart, an entitlements file edited on one
/// side of the development/Developer ID pair and not the other, the app sandbox
/// switched back on by an Xcode setting sweep. Each of those produces a build
/// that installs nothing and a failure a long way from its cause.
///
/// It reads the repository through `#filePath`, so it checks the sources a
/// release is actually built from rather than a copy inside the test bundle.
struct DistributionTests {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // RetreatTests
        .deletingLastPathComponent()  // Retreat
        .deletingLastPathComponent()  // repository root

    static let projectFile = root.appending(path: "Retreat/Retreat.xcodeproj/project.pbxproj")

    static func entitlements(_ relativePath: String) throws -> [String: Any] {
        let url = root.appending(path: "Retreat/Entitlements/\(relativePath)")
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return plist as? [String: Any] ?? [:]
    }

    static func networkExtensionValues(_ entitlements: [String: Any]) -> [String] {
        entitlements["com.apple.developer.networking.networkextension"] as? [String] ?? []
    }

    // MARK: - Entitlements

    /// The one transformation that separates a development signature from a
    /// shipping one, and the one most likely to be forgotten: a Network
    /// Extension shipped as a *system extension* under Developer ID must carry
    /// the `-systemextension`-suffixed value.
    @Test("The Developer ID entitlements are the development ones with the systemextension suffix")
    func developerIDEntitlementsCarryTheSuffixedValue() throws {
        for target in ["RetreatFilter", "RetreatDaemon"] {
            let development = Self.networkExtensionValues(
                try Self.entitlements("\(target).entitlements")
            )
            let release = Self.networkExtensionValues(
                try Self.entitlements("DeveloperID/\(target).entitlements")
            )

            #expect(development == ["content-filter-provider"], "\(target) development value")
            #expect(
                release == development.map { "\($0)-systemextension" },
                "\(target)'s Developer ID entitlements must be the development ones, suffixed"
            )
        }
    }

    @Test("The app's entitlements are the same for development and Developer ID")
    func theAppEntitlementsMatch() throws {
        let development = try Self.entitlements("Retreat.entitlements")
        let release = try Self.entitlements("DeveloperID/Retreat.entitlements")

        #expect(development["com.apple.developer.system-extension.install"] as? Bool == true)
        #expect(release["com.apple.developer.system-extension.install"] as? Bool == true)
        // No Network Extension value on the app: it asks for the extension to
        // be installed and never runs one, so there is nothing to suffix.
        #expect(Self.networkExtensionValues(release).isEmpty)
    }

    /// The alternative half of ticket 0016's open question. An empty file is
    /// the point — see `Entitlements/DeveloperID/RetreatDaemon*`.
    @Test("The daemon's no-entitlement alternative exists and is empty")
    func theDaemonFallbackEntitlementsAreEmpty() throws {
        let fallback = try Self.entitlements("DeveloperID/RetreatDaemon-NoNetworkExtension.entitlements")

        #expect(fallback.isEmpty)
    }

    /// Nothing that is only meaningful inside the sandbox may be granted while
    /// the sandbox is off — an entitlement nothing enforces invites the belief
    /// that something does.
    @Test("No entitlements file asks for the app sandbox")
    func nothingAsksForTheSandbox() throws {
        for file in [
            "Retreat.entitlements", "RetreatDaemon.entitlements", "RetreatFilter.entitlements",
            "DeveloperID/Retreat.entitlements", "DeveloperID/RetreatDaemon.entitlements",
            "DeveloperID/RetreatFilter.entitlements",
        ] {
            let entitlements = try Self.entitlements(file)
            #expect(entitlements["com.apple.security.app-sandbox"] == nil, "\(file)")
            #expect(entitlements["com.apple.security.application-groups"] == nil, "\(file)")
        }
    }

    // MARK: - Build settings

    /// ADR 0008's consequence, and ticket 0016's decision: a sandboxed app can
    /// install neither a system extension nor a launch daemon, so Retreat's app
    /// target is not sandboxed. Recorded here because it is a distribution
    /// decision that a single Xcode checkbox can undo.
    @Test("The app target is not sandboxed")
    func theAppTargetIsNotSandboxed() throws {
        let project = try String(contentsOf: Self.projectFile, encoding: .utf8)

        #expect(!project.contains("ENABLE_APP_SANDBOX = YES"))
        #expect(project.contains("ENABLE_APP_SANDBOX = NO"))
    }

    /// Notarization requires the hardened runtime on every executable in the
    /// bundle.
    @Test("Every code target enables the hardened runtime")
    func everyTargetHardensTheRuntime() throws {
        let project = try String(contentsOf: Self.projectFile, encoding: .utf8)
        let enabled = project.components(separatedBy: "ENABLE_HARDENED_RUNTIME = YES").count - 1
        let disabled = project.components(separatedBy: "ENABLE_HARDENED_RUNTIME = NO").count - 1

        // Three code targets × Debug and Release.
        #expect(enabled == 6)
        #expect(disabled == 0)
    }

    /// The identifiers travel through the daemon's plist, the filter's
    /// configuration, the app's activation request and the release script. They
    /// are only safe to state in six places if something checks they agree.
    @Test("The bundle identifiers in the project match the ones the code names")
    func theBundleIdentifiersAgree() throws {
        let project = try String(contentsOf: Self.projectFile, encoding: .utf8)

        for identifier in [
            RetreatDaemonService.appBundleIdentifier,
            RetreatDaemonService.launchDaemonLabel,
            SystemExtensionActivator.providerBundleIdentifier,
        ] {
            #expect(
                project.contains("PRODUCT_BUNDLE_IDENTIFIER = \(identifier);"),
                "no target builds \(identifier)"
            )
        }

        let plist = try String(
            contentsOf: Self.root.appending(
                path: "Retreat/RetreatDaemon/\(RetreatDaemonService.launchDaemonLabel).plist"
            ),
            encoding: .utf8
        )
        #expect(plist.contains(RetreatDaemonService.machServiceName))
        #expect(plist.contains(RetreatDaemonService.appBundleIdentifier))
    }

    // MARK: - What ships beside the app

    /// ADR 0019 and story 94. The About box claims a licence; the file has to
    /// be there for the claim to be true.
    @Test("The repository carries the MIT licence the About box names")
    func theLicenceFileExists() throws {
        let licence = try String(
            contentsOf: Self.root.appending(path: "LICENSE"),
            encoding: .utf8
        )

        #expect(AboutInfo.licence == "MIT License")
        #expect(licence.hasPrefix("MIT License"))
        #expect(licence.contains("WITHOUT WARRANTY OF ANY KIND"))
    }

    @Test("The release and uninstall scripts exist and are executable")
    func theScriptsExist() throws {
        for script in ["release.sh", "appcast-entry.sh", "sparkle-keys.sh", "uninstall.sh"] {
            let url = Self.root.appending(path: "Scripts/\(script)")
            #expect(FileManager.default.isExecutableFile(atPath: url.path), "Scripts/\(script)")
        }
    }

    /// Scope item 1 asks for every identifier and entitlement to be written
    /// down in one place. A document that stopped naming one of them would be a
    /// document nobody could sign a release from.
    @Test("docs/distribution.md names every identifier and entitlement")
    func theDocumentNamesEverything() throws {
        let document = try String(
            contentsOf: Self.root.appending(path: "docs/distribution.md"),
            encoding: .utf8
        )

        for name in [
            "com.redspring.Retreat",
            "com.redspring.Retreat.filter",
            "com.redspring.Retreat.daemon",
            "TJ3XUYKKCF",
            "com.apple.developer.system-extension.install",
            "com.apple.developer.networking.networkextension",
            "content-filter-provider-systemextension",
        ] {
            #expect(document.contains(name), "docs/distribution.md never mentions \(name)")
        }
    }
}
