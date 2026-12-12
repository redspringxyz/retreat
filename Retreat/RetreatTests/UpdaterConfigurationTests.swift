import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// What Retreat's updater is allowed to be, before any of it runs.
///
/// Two ADRs meet here. ADR 0011 forbids usage analytics, and an updater is the
/// classic place one arrives by default — Sparkle will happily send a system
/// profile with every check, and that is a per-Mac usage ping however it is
/// labelled. ADR 0017 permits the update check itself and nothing more.
@MainActor
struct UpdaterConfigurationTests {
    private let configuration = UpdaterConfiguration.retreat

    /// ADR 0011, as the flag Sparkle reads. `sendsSystemProfile` attaches OS
    /// version, model, language, CPU and app-usage counters to the feed
    /// request; Retreat sends none of it.
    @Test("The updater sends no system profile")
    func theUpdaterSendsNoSystemProfile() {
        #expect(configuration.sendsSystemProfile == false)
    }

    @Test("Sparkle cannot opt into silent installs, and the real delegate receives both gates")
    func installationPolicy() {
        #expect(configuration.automaticallyDownloadsUpdates == false)
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUAllowsAutomaticUpdates") as? Bool == false)
        for selector in [
            "updater:shouldProceedWithUpdate:updateCheck:error:",
            "updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:",
            "updater:willInstallUpdateOnQuit:immediateInstallationBlock:",
            "updater:didAbortWithError:",
        ] {
            #expect(SparkleUpdater.instancesRespond(to: NSSelectorFromString(selector)))
        }
    }

    /// The feed request is the whole of the network use ADR 0017 permits, so it
    /// must carry nothing that identifies this Mac or this person: no query
    /// items, no path component standing in for one.
    @Test("The feed URL carries no identifier")
    func theFeedURLCarriesNoIdentifier() throws {
        let url = configuration.feedURL
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))

        #expect(components.scheme == "https")
        #expect(components.query == nil)
        #expect(components.queryItems == nil)
        #expect(components.user == nil)
        #expect(components.fragment == nil)
        for identifier in ["uuid", "id=", "machine", "serial", "user", "profile", "install"] {
            #expect(
                url.absoluteString.range(of: identifier, options: .caseInsensitive) == nil,
                "the feed URL looks like it identifies something: \(identifier)"
            )
        }
    }

    /// The feed lives on Retreat's own domain (issue #32): the URL is baked
    /// into every shipped build, so it has to be one Retreat controls — moving
    /// a feed means shipping one last update at the old URL. The host and path
    /// are pinned here because `Scripts/publish-appcast.sh` uploads to the
    /// bucket behind this exact URL, and the two must not drift apart.
    @Test("The feed URL is the hosted appcast")
    func theFeedURLIsTheHostedAppcast() {
        #expect(configuration.feedURL.host() == "updates.retreat.computer")
        #expect(configuration.feedURL.path() == "/appcast.xml")
    }

    /// Scope item 5, as something a test can hold: the updater's only contact
    /// with the Commitment authority is asking what the state is. It cannot
    /// activate, strengthen, extend, validate or announce — and the client it
    /// holds is the same object the rest of the app holds, so this is a
    /// statement about what the updater *does*, not about what it was handed.
    @Test("The updater only ever asks the daemon what is happening")
    func theUpdaterOnlyEverAsks() async throws {
        let authority = StubCommitmentAuthorityClient(
            currentStatus: SampleCollection.activeStatus())
        let driver = FakeUpdater()
        let notices = RecordingUpdateNotices()
        let controller = UpdateController(
            driver: driver,
            authority: authority,
            notices: notices,
            checksAutomatically: true
        )

        await driver.stageUpdate(StagedUpdate(version: "1.2"))
        let ended = Date.now
        let expired = DaemonStatus(observedAt: ended, commitment: .expired(endedAt: ended))
        authority.publish(expired)
        controller.apply(expired)
        try await pollUntil { driver.didInstall }

        #expect(authority.activationRequests.isEmpty)
        #expect(authority.strengthenRequests.isEmpty)
        #expect(authority.extensionRequests.isEmpty)
        #expect(authority.validationRequests == 0)
        #expect(authority.userInterfaceAnnouncements == 0)
    }

    /// The seam debug builds are wired to (`RetreatApp.makeUpdater()`): it
    /// accepts the preference and looks for nothing, which is the honest
    /// behaviour for a build that could not verify an update anyway.
    @Test("The stand-in updater stages nothing")
    func theStandInUpdaterStagesNothing() {
        let updater = NoUpdater()

        updater.setChecksAutomatically(true)

        #expect(updater.checksAutomatically)
        #expect(updater.installationDecider == nil)
    }
}
