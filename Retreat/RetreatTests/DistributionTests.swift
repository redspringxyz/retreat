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
@MainActor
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

    /// The `XCBuildConfiguration` blocks that build `identifier`, as raw project
    /// text. Splitting on the `isa` line gives one chunk per configuration,
    /// because a configuration's settings always follow its own `isa`.
    static func configurations(building identifier: String, in project: String) -> [String] {
        project
            .components(separatedBy: "isa = XCBuildConfiguration;")
            .dropFirst()
            .filter { $0.contains("PRODUCT_BUNDLE_IDENTIFIER = \(identifier);") }
    }

    /// Every `PBXCopyFilesBuildPhase` block, as raw project text, each cut at
    /// its own closing brace so one phase's settings cannot be read off the
    /// next one.
    static func copyPhases(in project: String) -> [String] {
        project
            .components(separatedBy: "isa = PBXCopyFilesBuildPhase;")
            .dropFirst()
            .map { $0.components(separatedBy: "\n\t\t};").first ?? $0 }
    }

    /// One build setting's value, quotes stripped. `nil` when the configuration
    /// does not state it — an unstated setting is exactly what these tests are
    /// for, so it is never silently read as a default.
    static func setting(_ name: String, in configuration: String) -> String? {
        let parts = configuration.components(separatedBy: "\(name) = ")
        guard parts.count == 2 else { return nil }
        let value = String(parts[1].prefix { $0 != ";" })
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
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

    /// Issue #60: this test used to assert the opposite — that the app carries
    /// no Network Extension value, "because it never runs one" — and that
    /// reasoning shipped a build whose extension could never activate. Apple DTS
    /// (thread 737894) requires the entitlement on the **container app** as well
    /// as on the extension; without it `sysextd` refuses the activation by
    /// policy and the app sees `extensionNotFound` (4).
    ///
    /// The development file is deliberately *not* the same: development builds
    /// are signed for development or not at all (CI signs nothing) and never
    /// activate the real extension, so nothing there has been observed to need
    /// the value. If a development-signed build in developer mode ever meets the
    /// same policy refusal, the fix is the plain `content-filter-provider` value
    /// in `Entitlements/Retreat.entitlements` — that has not been seen.
    @Test("The Developer ID app carries the container-app Network Extension entitlement")
    func theAppCarriesTheContainerAppNetworkExtensionEntitlement() throws {
        let development = try Self.entitlements("Retreat.entitlements")
        let release = try Self.entitlements("DeveloperID/Retreat.entitlements")

        #expect(development["com.apple.developer.system-extension.install"] as? Bool == true)
        #expect(release["com.apple.developer.system-extension.install"] as? Bool == true)
        #expect(
            Self.networkExtensionValues(release) == ["content-filter-provider-systemextension"],
            "the Developer ID container app must carry the suffixed value (issue #60)"
        )
    }

    /// `Scripts/release.sh`'s post-sign check is the only thing standing between
    /// a wrong entitlements file and a shipped build that can activate nothing —
    /// and until issue #60 it looked for the suffixed value on the extension
    /// alone. This asserts it now looks for it four times: on the extension, on
    /// the container app (issue #60), on the wrapped daemon executable (issue
    /// #82), and on the extension inside the wrapper (issue #88). A
    /// reformatting of the script that trips this test is meant to be re-read,
    /// not deleted.
    ///
    /// The pattern is the whole check, `>/dev/null` included, because the
    /// redirection is what makes it read its input to the end — see
    /// `noScriptFeedsAnEarlyExitingConsumer` and issue #86.
    @Test("The release script checks the suffixed value on every signed component")
    func theReleaseScriptVerifiesEverySignedComponent() throws {
        let script = try String(
            contentsOf: Self.root.appending(path: "Scripts/release.sh"),
            encoding: .utf8
        )
        let pattern = "grep 'content-filter-provider-systemextension' >/dev/null"
        let checks = script.components(separatedBy: pattern).count - 1

        #expect(script.contains("com.apple.developer.system-extension.install"))
        #expect(
            checks == 4,
            """
            release.sh must check the suffixed value on the app, the extension \
            (issue #60), the wrapped daemon (issue #82) and the extension inside \
            the wrapper (issue #88)
            """
        )
    }

    /// Issue #86, and the reason a correct build failed its own verification.
    /// The scripts run under `set -o pipefail`, where a consumer that stops
    /// reading — `grep -q`, `head`, `grep -m1` — leaves the producer to die of
    /// SIGPIPE; the pipeline's status becomes 141 and `||` reads it as "the check
    /// did not pass". The signed daemon wrapper's `Identifier=` is line 2 of
    /// `codesign --display --verbose=2`'s fourteen, so the check failed *because*
    /// it matched, on a build that was correct.
    ///
    /// The rule that replaces it is mechanical, so it can be checked mechanically:
    /// a check consumes all of its input — `grep … >/dev/null` rather than
    /// `grep -q`, `sed -n '1p'` rather than `head -1`. Every shell script in
    /// `Scripts/` is held to it, not `release.sh` alone: the next verification
    /// written is as likely to land in the dev loop or the uninstaller.
    ///
    /// Comments are excluded, because the rule is written down in `release.sh`
    /// beside `set -euo pipefail` and names the forms it forbids.
    @Test("No script pipes a verification into a consumer that stops reading")
    func noScriptFeedsAnEarlyExitingConsumer() throws {
        let directory = Self.root.appending(path: "Scripts")
        let scripts = try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sh" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        for expected in ["release.sh", "dev-daemon.sh", "uninstall.sh"] {
            try #require(
                scripts.contains { $0.lastPathComponent == expected },
                "Scripts/\(expected) is not among the scripts this test found"
            )
        }

        for script in scripts {
            let commands = try String(contentsOf: script, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
                .joined(separator: "\n")

            for consumer in ["grep -q", "head -", "| head", "grep -m"] {
                #expect(
                    !commands.contains(consumer),
                    """
                    Scripts/\(script.lastPathComponent) feeds a pipeline into `\(consumer)`, \
                    which stops reading and leaves the producer to die of SIGPIPE — 141, which \
                    pipefail reports as a failed check (issue #86). Consume the whole input: \
                    `grep … >/dev/null`, `sed -n '1p'`.
                    """
                )
            }
        }
    }

    /// The shape the daemon shipped in between issues #73 and #82, kept
    /// reachable so the observation behind both can be reproduced. An empty file
    /// is the point — see `Entitlements/DeveloperID/RetreatDaemon*`.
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

    /// Issue #69, and the reason Retreat's filter activated on no Mac at all:
    /// `sysextd` requires a system extension's bundle and executable to be named
    /// by its **bundle identifier**. Ours were named by the target —
    /// `RetreatFilter.systemextension` holding `RetreatFilter` — and sysextd's
    /// internal validation, which compares the identifier against the service
    /// path, refused every activation with the uninformative
    /// `extensionNotFound` (4) (Apple DTS [forum thread
    /// 133499](https://developer.apple.com/forums/thread/133499)).
    ///
    /// `PRODUCT_NAME` is what produces the name, and it is Xcode's most
    /// ordinary-looking setting: `$(TARGET_NAME)` is the template default, so
    /// any new target, any settings sweep, any "helpful" tidy restores the
    /// broken value. `PRODUCT_MODULE_NAME` is pinned beside it because
    /// `PRODUCT_NAME` otherwise names the Swift module too — the identifier,
    /// sanitised, would silently make the extension's own Info.plist name a
    /// principal class that does not exist.
    @Test("The filter's system extension is named by its bundle identifier")
    func theFilterProductIsNamedByItsBundleIdentifier() throws {
        let project = try String(contentsOf: Self.projectFile, encoding: .utf8)
        let identifier = SystemExtensionActivator.providerBundleIdentifier
        let configurations = Self.configurations(building: identifier, in: project)

        try #require(
            configurations.count == 2,
            "expected the filter's Debug and Release configurations; found \(configurations.count)"
        )

        for configuration in configurations {
            let productName = try #require(
                Self.setting("PRODUCT_NAME", in: configuration),
                "the filter configuration states no PRODUCT_NAME"
            )
            #expect(
                productName == identifier || productName == "$(PRODUCT_BUNDLE_IDENTIFIER)",
                """
                the filter's PRODUCT_NAME must be its bundle identifier, not \
                \(productName) — sysextd refuses anything else (issue #69)
                """
            )

            let moduleName = try #require(
                Self.setting("PRODUCT_MODULE_NAME", in: configuration),
                "the filter must pin PRODUCT_MODULE_NAME, or PRODUCT_NAME renames the module"
            )
            #expect(moduleName == "RetreatFilter")
        }

        #expect(
            project.contains("path = \(identifier).systemextension;"),
            "the embedded product reference must name the bundle the target now builds"
        )
    }

    /// The other half of the same fix. `NEProviderClasses` names the class macOS
    /// instantiates inside the extension; it is stated once, as
    /// `$(PRODUCT_MODULE_NAME).FilterDataProvider`, and resolves to
    /// `RetreatFilter.FilterDataProvider` only while the module name stays
    /// pinned. A wrong name here is not a build failure — it is an extension
    /// that installs and then does nothing.
    ///
    /// `NSSystemExtensionUsageDescription` is the sentence macOS shows when it
    /// asks for approval. Its wording is not reachable by the copy sweep tests,
    /// which read Swift sources; this only holds it to existing.
    @Test("The filter's Info.plist names its principal class through the pinned module name")
    func theFilterPlistNamesItsPrincipalClass() throws {
        let url = Self.root.appending(path: "Retreat/RetreatFilter/Info.plist")
        let plist = try PropertyListSerialization.propertyList(
            from: try Data(contentsOf: url),
            format: nil
        ) as? [String: Any] ?? [:]

        let networkExtension = try #require(plist["NetworkExtension"] as? [String: Any])
        let providers = try #require(networkExtension["NEProviderClasses"] as? [String: String])
        #expect(providers["com.apple.networkextension.filter-data"]
            == "$(PRODUCT_MODULE_NAME).FilterDataProvider")

        let usage = try #require(
            plist["NSSystemExtensionUsageDescription"] as? String,
            "macOS asks for approval with this sentence (issue #69)"
        )
        #expect(!usage.isEmpty)
    }

    // MARK: - The daemon's wrapper bundle

    /// Where the daemon's executable lives inside `Retreat.app`, stated once
    /// here and pinned everywhere it is repeated below.
    static let daemonWrapperPath = "Contents/Library/Helpers/RetreatDaemon.app"
    static let daemonExecutablePath =
        "Contents/Library/Helpers/RetreatDaemon.app/Contents/MacOS/RetreatDaemon"

    /// The wrapper's own copy of the system extension (issue #88).
    static let daemonSystemExtensionPath =
        "Contents/Library/Helpers/RetreatDaemon.app/Contents/Library/SystemExtensions/"
        + "com.redspring.Retreat.filter.systemextension"

    /// Issue #82, and the reason Retreat's filter armed on no Mac at all.
    ///
    /// The daemon arms and disarms the content filter through `NEFilterManager`
    /// (ADR 0014), which needs `content-filter-provider-systemextension` — a
    /// **restricted** entitlement, meaningless unless a provisioning profile
    /// authorizes it. A bare Mach-O cannot embed one, and both halves of that
    /// were observed on 2026-07-26 (issue #73): signed with the entitlement, AMFI
    /// killed the daemon at exec; signed without it, the daemon ran and reported
    /// `filterConfigurationIsEnabled: false`.
    ///
    /// Apple's [Signing a daemon with a restricted
    /// entitlement](https://developer.apple.com/documentation/xcode/signing-a-daemon-with-a-restricted-entitlement)
    /// gives the one supported shape: an *app* target whose product is a bundle,
    /// so it can carry `Contents/embedded.provisionprofile`. That makes the
    /// product type this test pins the load-bearing setting — a target rebuilt
    /// from the command-line-tool template looks tidier and enforces nothing.
    @Test("The daemon's product is an app-like wrapper bundle, embedded in Contents/Library/Helpers")
    func theDaemonShipsWrappedInAnAppLikeBundle() throws {
        let project = try String(contentsOf: Self.projectFile, encoding: .utf8)

        #expect(
            project.contains("path = RetreatDaemon.app;"),
            "the daemon's product reference must be the wrapper bundle, not a bare executable"
        )
        #expect(
            project.contains("productType = \"com.apple.product-type.application\";"),
            "only a bundle-producing product type can embed a provisioning profile (issue #82)"
        )
        #expect(
            !project.contains("productType = \"com.apple.product-type.tool\";"),
            "no target may build the daemon as a bare Mach-O tool again (issue #82)"
        )
        #expect(
            project.contains("dstPath = Contents/Library/Helpers;"),
            "the Embed Daemon copy phase must put the wrapper at \(Self.daemonWrapperPath)"
        )
    }

    /// `SMAppService` resolves `BundleProgram` relative to the containing app
    /// bundle, so this one string is what launchd execs. It has to travel
    /// through the wrapper: a path back to `Contents/MacOS/RetreatDaemon` is a
    /// daemon that either does not exist or carries no profile.
    @Test("The launchd job's BundleProgram points at the executable inside the wrapper")
    func theLaunchdJobPointsInsideTheWrapper() throws {
        let url = Self.root.appending(
            path: "Retreat/RetreatDaemon/\(RetreatDaemonService.launchDaemonLabel).plist"
        )
        let plist = try PropertyListSerialization.propertyList(
            from: try Data(contentsOf: url),
            format: nil
        ) as? [String: Any] ?? [:]

        let bundleProgram = try #require(
            plist["BundleProgram"] as? String,
            "the launchd job states no BundleProgram"
        )
        #expect(
            bundleProgram == Self.daemonExecutablePath,
            "BundleProgram must name the wrapped executable (issue #82); found \(bundleProgram)"
        )
        #expect(plist["Program"] == nil, "an absolute Program breaks the bundle-relative identity")
    }

    /// The wrapper is packaging, not an app. Apple's instructions name the
    /// Info.plist keys to delete, and each one asks macOS to treat the process
    /// as a UI application — a principal class to instantiate, a storyboard to
    /// load, termination behaviour only AppKit implements. The daemon links no
    /// AppKit and runs as root outside any login session (ADR 0013), so any of
    /// these arriving through an `INFOPLIST_KEY_…` setting would be a promise
    /// nothing keeps.
    @Test("The daemon's wrapper declares no app-specific Info.plist keys")
    func theWrapperCarriesNoAppSpecificInfoPlistKeys() throws {
        let project = try String(contentsOf: Self.projectFile, encoding: .utf8)
        let configurations = Self.configurations(
            building: RetreatDaemonService.launchDaemonLabel,
            in: project
        )

        try #require(
            configurations.count == 2,
            "expected the daemon's Debug and Release configurations; found \(configurations.count)"
        )

        for configuration in configurations {
            for key in [
                "NSPrincipalClass", "NSMainStoryboardFile", "NSSupportsSuddenTermination",
                "NSSupportsAutomaticTermination", "CFBundleIconFile",
            ] {
                #expect(
                    !configuration.contains("INFOPLIST_KEY_\(key)"),
                    "the daemon wrapper must not declare \(key) (issue #82)"
                )
            }

            #expect(
                Self.setting("ENABLE_APP_SANDBOX", in: configuration) == "NO",
                "the App Sandbox is not appropriate for a daemon, and Apple says to remove it"
            )
            #expect(
                Self.setting("ENABLE_HARDENED_RUNTIME", in: configuration) == "YES",
                "notarization requires it, and so does the restricted entitlement"
            )
            #expect(
                Self.setting("PRODUCT_BUNDLE_IDENTIFIER", in: configuration)
                    == RetreatDaemonService.launchDaemonLabel,
                "the wrapper's identifier must match the App ID its profile is minted for"
            )
        }
    }

    /// Issue #88, and the reason issue #82's armed filter enforced nothing.
    ///
    /// `NEFilterManager` resolves `providerBundleIdentifier` **inside the
    /// calling process's own bundle** — `Contents/Library/SystemExtensions` and
    /// `Contents/PlugIns` — and computes the provider's designated requirement
    /// from what it finds there. The daemon is the process that arms the filter
    /// (ADR 0013, ADR 0014), and the wrapper #82 gave it had neither directory,
    /// so `nesessionmanager` refused every session with "Content filter
    /// provider is not installed" while the configuration read enabled.
    ///
    /// So the extension is embedded **twice**, and both embeddings are pinned
    /// here. Removing the app's copy would be worse than the bug: that is the
    /// one `sysextd` activates, from `/Applications`, and it is the only place
    /// `sysextd` accepts an activation from.
    @Test("The system extension is embedded in the app and in the daemon's wrapper")
    func theExtensionIsEmbeddedInBothBundles() throws {
        let project = try String(contentsOf: Self.projectFile, encoding: .utf8)
        let identifier = SystemExtensionActivator.providerBundleIdentifier
        let embedding = Self.copyPhases(in: project)
            .filter { $0.contains("\(identifier).systemextension in ") }

        try #require(
            embedding.count == 2,
            """
            the extension must be embedded twice — once in Retreat.app for \
            sysextd, once in the daemon's wrapper for NEFilterManager (issue \
            #88); found \(embedding.count) copy phase(s)
            """
        )

        // The app's copy, at $(SYSTEM_EXTENSIONS_FOLDER_PATH), which expands to
        // Retreat.app/Contents/Library/SystemExtensions.
        #expect(
            embedding.contains { $0.contains("dstPath = \"$(SYSTEM_EXTENSIONS_FOLDER_PATH)\";") },
            "Retreat.app must keep the copy sysextd activates"
        )
        // The wrapper's copy. `dstSubfolderSpec = 1` is the built product's own
        // wrapper, so this lands inside RetreatDaemon.app rather than beside it.
        let wrapperPhase = try #require(
            embedding.first { $0.contains("dstPath = Contents/Library/SystemExtensions;") },
            "no copy phase puts the extension at \(Self.daemonSystemExtensionPath)"
        )
        #expect(
            wrapperPhase.contains("dstSubfolderSpec = 1;"),
            "the wrapper's copy must be relative to the daemon target's own bundle"
        )
    }

    /// The two copies have to be the same bundle, or the designated requirement
    /// `NEFilterManager` computes from the wrapper's copy is not the one macOS
    /// holds for the extension `sysextd` activated — the same refusal by
    /// another route.
    ///
    /// Both `PBXBuildFile` entries naming the same `fileRef` is what makes them
    /// one product built once, rather than two things that happen to share a
    /// name. The dependency count is the other half: the copy is only there to
    /// be copied if `RetreatFilter` is built first, and two targets — the app
    /// and the daemon — now depend on it.
    @Test("Both embeddings are the one RetreatFilter product, built before the daemon")
    func bothEmbeddingsAreTheSameProduct() throws {
        let project = try String(contentsOf: Self.projectFile, encoding: .utf8)
        let identifier = SystemExtensionActivator.providerBundleIdentifier
        let references = project
            .split(separator: "\n")
            .filter {
                $0.contains("isa = PBXBuildFile;")
                    && $0.contains("\(identifier).systemextension")
            }
            .compactMap { Self.setting("fileRef", in: String($0)) }

        try #require(
            references.count == 2,
            "expected two PBXBuildFile entries for the extension; found \(references.count)"
        )
        #expect(
            Set(references).count == 1,
            """
            both embeddings must copy the one product the RetreatFilter target \
            builds, so the two copies carry the same identifier and signature \
            (issue #88); found \(Set(references))
            """
        )

        #expect(
            project.components(separatedBy: "remoteInfo = RetreatFilter;").count - 1 == 2,
            """
            Retreat and RetreatDaemon must both depend on RetreatFilter, or the \
            daemon's copy phase races the product it copies
            """
        )
    }

    /// `release.sh` signs inside-out, and issue #88 makes that two levels deep.
    /// Signing a bundle seals what is inside it, so the extension inside the
    /// wrapper has to be signed before the wrapper, and the wrapper before the
    /// app. An order that drifts produces a wrapper sealing a bundle it no
    /// longer matches — a signature failure a long way from its cause.
    @Test("The release script signs the wrapper's extension, then the wrapper, then the app")
    func theReleaseScriptSignsFromTheInsideOut() throws {
        let script = try String(
            contentsOf: Self.root.appending(path: "Scripts/release.sh"),
            encoding: .utf8
        )

        #expect(
            script.contains(
                "DAEMON_SYSTEM_EXTENSION_PATH=\"$DAEMON_WRAPPER_PATH"
                    + "/Contents/Library/SystemExtensions/$FILTER_BUNDLE_ID.systemextension\""
            ),
            "release.sh must name the path the copy phase produces (issue #88)"
        )
        // The wrapper's copy gets the filter's profile too, so the two copies
        // are the same bundle signed the same way.
        #expect(
            script.contains(
                "cp \"$FILTER_PROFILE\" "
                    + "\"$DAEMON_SYSTEM_EXTENSION/Contents/embedded.provisionprofile\""
            )
        )
        #expect(script.contains("issue #88"), "the failure it guards must name the ticket")

        var order: [Int] = []
        for target in ["$DAEMON_SYSTEM_EXTENSION", "$DAEMON_WRAPPER", "$SYSTEM_EXTENSION", "$APP"] {
            let signing = "sign \"\(target)\" "
            let range = try #require(
                script.range(of: signing),
                "release.sh never signs \(target)"
            )
            order.append(script.distance(from: script.startIndex, to: range.lowerBound))
        }
        #expect(
            order == order.sorted(),
            """
            release.sh must sign the extension inside the wrapper, then the \
            wrapper, then the app's extension, then the app — signing a bundle \
            seals what is inside it (issue #88)
            """
        )
    }

    /// Sparkle ships executables of its own — two XPC services, Autoupdate,
    /// Updater.app — and inside-out applies to them the way it applies to the
    /// daemon's wrapper: nested code first, entitlements preserved (the
    /// Downloader service is sandboxed by Sparkle on purpose), then the
    /// framework that seals them. And a release with Sparkle linked but no
    /// EdDSA public key is a release no installed Retreat could ever verify
    /// an update from, so the script must refuse it outright.
    @Test("The release script seals Sparkle's nested code and requires the update key")
    func theReleaseScriptSignsSparkleAndRequiresTheKey() throws {
        let script = try String(
            contentsOf: Self.root.appending(path: "Scripts/release.sh"),
            encoding: .utf8
        )

        #expect(script.contains("SPARKLE_FRAMEWORK=\"$APP/Contents/Frameworks/Sparkle.framework\""))
        #expect(
            script.contains("--preserve-metadata=entitlements"),
            "re-signing Sparkle's XPC services without preserving their entitlements strips the sandbox its Downloader ships with"
        )
        #expect(script.contains("RETREAT_SPARKLE_PUBLIC_KEY:-}\"")
            || script.contains("RETREAT_SPARKLE_PUBLIC_KEY:-}\" ]]"))
        #expect(script.contains("SUPublicEDKey"))

        // Nested code before the framework, the framework loop before the app:
        // signing a bundle seals what is inside it.
        let nested = try #require(
            script.range(of: "sign_sparkle_nested \"$service\""),
            "release.sh never signs Sparkle's XPC services"
        )
        let frameworks = try #require(
            script.range(of: "find \"$APP/Contents/Frameworks\" -maxdepth 1"),
            "release.sh never signs the vendored frameworks"
        )
        let app = try #require(script.range(of: "sign \"$APP\" "))
        #expect(nested.lowerBound < frameworks.lowerBound)
        #expect(frameworks.lowerBound < app.lowerBound)

        // The Autoupdate/Updater.app find must be one grouped expression: with
        // the outer parentheses missing, -print0 binds only to the second
        // alternative and Autoupdate is silently never signed — the 2026-07-29
        // notarization (submission 8c1dca34) refused the whole image over it.
        #expect(
            script.contains(
                #"\( \( -name 'Autoupdate' -type f \) -o \( -name 'Updater.app' -type d \) \)"#
            ),
            "the Sparkle nested-code find lost its outer grouping (-print0 must apply to both alternatives)"
        )
        // And the script must read the team back off every nested executable
        // after signing, so a skipped file fails here instead of at the notary.
        for file in [
            "Autoupdate", "Updater.app", "XPCServices/Downloader.xpc",
            "XPCServices/Installer.xpc",
        ] {
            #expect(
                script.contains(file),
                "release.sh no longer verifies Sparkle's \(file) after signing"
            )
        }
        #expect(script.contains("^TeamIdentifier=$TEAM_ID\\$"))
    }

    /// The wrapper is worth nothing without the profile inside it, and the
    /// profile is the one thing `release.sh` cannot produce. This holds the
    /// script to naming the file, putting it where Apple's structure says, and
    /// reading the entitlement back off the executable that actually runs.
    @Test("The release script embeds the daemon profile and verifies the wrapped executable")
    func theReleaseScriptEmbedsTheDaemonProfile() throws {
        let script = try String(
            contentsOf: Self.root.appending(path: "Scripts/release.sh"),
            encoding: .utf8
        )

        #expect(script.contains("Retreat_Daemon_Developer_ID.provisionprofile"))
        #expect(script.contains("DAEMON_WRAPPER_PATH=\"\(Self.daemonWrapperPath)\""))
        #expect(script.contains("$DAEMON_WRAPPER/Contents/embedded.provisionprofile"))
        #expect(script.contains("issue #82"), "the failure it guards must name the ticket")
    }

    /// Four files spell the same path out, and a build where they disagree is a
    /// daemon that never launches or an uninstall command that does nothing. The
    /// Swift side is pinned by `UninstallTests`; these are the shell halves.
    @Test("Nothing still reaches for the daemon at the pre-wrapper path")
    func nothingNamesTheUnwrappedPath() throws {
        for path in ["Scripts/uninstall.sh", "Scripts/dev-daemon.sh", "Scripts/release.sh"] {
            let script = try String(
                contentsOf: Self.root.appending(path: path),
                encoding: .utf8
            )
            #expect(
                !script.contains("$APP/Contents/MacOS/RetreatDaemon"),
                "\(path) still reaches for the unwrapped daemon (issue #82)"
            )
            #expect(
                script.contains(Self.daemonWrapperPath),
                "\(path) must name the wrapper it works through"
            )
        }
    }

    // MARK: - The macOS floor

    /// Issue #67. ADR 0009 promises macOS 15 or later, the README says `macOS
    /// 15+` and `RetreatCore/Package.swift` says `.macOS(.v15)` — but every
    /// build configuration carried `15.7`, Xcode's default from the Mac the
    /// project was created on. `MACOSX_DEPLOYMENT_TARGET` becomes the
    /// `LSMinimumSystemVersion` Launch Services reads, so the first external
    /// install found the disagreement: a Mac running macOS 15.1 refused the
    /// release DMG's app as "not compatible with this Mac."
    ///
    /// The number lives in eight configurations, which is exactly the shape an
    /// Xcode settings sweep restores in one click. Raising it removes Macs from
    /// the supported set, and which Macs Retreat supports is ADR 0009's to
    /// decide — so a change here belongs in that ADR before it belongs in the
    /// project file.
    @Test("Every build configuration targets macOS 15.0")
    func everyConfigurationTargetsTheDocumentedFloor() throws {
        let project = try String(contentsOf: Self.projectFile, encoding: .utf8)
        let declared = project
            .components(separatedBy: "MACOSX_DEPLOYMENT_TARGET = ")
            .dropFirst()
            .map { String($0.prefix { character in character != ";" }) }

        #expect(!declared.isEmpty, "the project declares no deployment target at all")
        #expect(
            Set(declared) == ["15.0"],
            "every configuration must target 15.0 (ADR 0009, issue #67); found \(Set(declared))"
        )
    }

    /// The project file holds the setting; the built bundle carries the claim,
    /// and the claim is what a Mac refuses to launch. The two can part company —
    /// an "update to recommended settings" accepted in Xcode, a per-target
    /// override typed into the build settings editor, an older archive re-signed
    /// — so `release.sh` reads `LSMinimumSystemVersion` off the app and the
    /// extension it is about to notarize. A wrong floor stops the release on the
    /// build machine instead of arriving on someone else's Mac (issue #67).
    @Test("The release script checks the shipped floor on the app and the extension")
    func theReleaseScriptVerifiesTheShippedFloor() throws {
        let script = try String(
            contentsOf: Self.root.appending(path: "Scripts/release.sh"),
            encoding: .utf8
        )

        #expect(script.contains("LSMinimumSystemVersion"))
        #expect(script.contains("\"15.0\""), "release.sh must name the floor it enforces")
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
        for script in [
            "release.sh", "appcast-entry.sh", "sparkle-keys.sh", "publish-appcast.sh",
            "ship.sh", "uninstall.sh",
        ] {
            let url = Self.root.appending(path: "Scripts/\(script)")
            #expect(FileManager.default.isExecutableFile(atPath: url.path), "Scripts/\(script)")
        }
    }

    /// ship.sh owns ordering and the version numbers and nothing else. Every
    /// refusal lives in the stage that owns it, so the commands those stages
    /// are built from must never appear here — a ship.sh that ran codesign
    /// itself would be a second signing path for the checks to miss. And
    /// nothing public may happen before the notarized image exists: the push
    /// comes after the build stage, which is the property that makes a
    /// mid-run failure leave the world unchanged.
    @Test("ship.sh sequences the stage scripts and reimplements none of them")
    func shipComposesTheStages() throws {
        let script = try String(
            contentsOf: Self.root.appending(path: "Scripts/ship.sh"),
            encoding: .utf8
        )

        for stage in [
            "Scripts/release.sh\" --check",
            "Scripts/release.sh\"\n",
            "Scripts/appcast-entry.sh",
            "Scripts/publish-appcast.sh",
        ] {
            #expect(script.contains(stage), "ship.sh no longer runs \(stage)")
        }
        for owned in ["codesign ", "notarytool", "hdiutil", "stapler staple", "wrangler r2"] {
            #expect(
                !script.contains(owned),
                "ship.sh runs `\(owned)` itself — that belongs to a stage script and its checks"
            )
        }

        let build = try #require(script.range(of: "Scripts/release.sh\"\n"))
        let push = try #require(script.range(of: "push --quiet origin main"))
        #expect(
            build.lowerBound < push.lowerBound,
            "ship.sh must push only after the notarized image exists"
        )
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
            "com.redspring.Retreat.filter.systemextension",
            "com.redspring.Retreat.daemon",
            "TJ3XUYKKCF",
            "com.apple.developer.system-extension.install",
            "com.apple.developer.networking.networkextension",
            "content-filter-provider-systemextension",
            Self.daemonWrapperPath,
            Self.daemonSystemExtensionPath,
            "Retreat_Daemon_Developer_ID.provisionprofile",
        ] {
            #expect(document.contains(name), "docs/distribution.md never mentions \(name)")
        }
    }
}
