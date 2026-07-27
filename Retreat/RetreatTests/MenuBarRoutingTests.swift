import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// Where a menu bar entry lands once the window is up — the second half of "no
/// menu path can start a second Commitment".
///
/// ``MenuBarPresentationTests`` establishes that the start entry is not
/// *offered* while a Commitment runs. This establishes that it would not start
/// one even if it were: the routing re-reads the status and sends every start to
/// strengthening (ADR 0006, story 30). Two independent layers, because the rule
/// is the product.
@MainActor
struct MenuBarRoutingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var activeStates: [EnforcementStatus] {
        [
            .active(SampleCollection.commitment(observedAt: now)),
            .active(SampleCollection.commitment(health: .degraded, observedAt: now)),
        ]
    }

    @Test func aStartRequestBecomesStrengtheningWhileACommitmentIsRunning() {
        for status in activeStates {
            #expect(
                MenuBarRouting.destination(of: .startCommitment, in: status)
                    == .strengthen(.addWebsites)
            )
            #expect(
                MenuBarRouting.destination(of: .addWebsites, in: status)
                    == .strengthen(.addWebsites)
            )
            #expect(
                MenuBarRouting.destination(of: .extend, in: status) == .strengthen(.extend)
            )
        }
    }

    /// A strengthen entry clicked after the Commitment ended lands on the
    /// window, never on a sheet for a Commitment that is gone.
    @Test func aStaleStrengthenRequestLandsOnTheWindow() {
        for intent in [MenuBarIntent.addWebsites, .extend] {
            #expect(MenuBarRouting.destination(of: intent, in: .idle) == .mainWindow)
        }
    }

    @Test func quitIsHandledByTheMenuItselfInEveryState() {
        let states: [EnforcementStatus] = [
            .setupIncomplete, .idle, .enforcementUnverified(.failedOpen),
            .expired(endedAt: now),
        ] + activeStates

        for status in states {
            #expect(MenuBarRouting.destination(of: .quit, in: status) == .quit)
        }
    }

    @Test func aStartRequestEntersTheActivationFlowOnlyFromIdle() {
        #expect(MenuBarRouting.destination(of: .startCommitment, in: .idle) == .activationFlow)

        // Nowhere else. A menu that somehow asked to start before setup passed,
        // or while enforcement is unverified, gets the window — not a flow that
        // would be refused at the end of it.
        for status in [
            EnforcementStatus.setupIncomplete, .enforcementUnverified(.failedOpen),
            .expired(endedAt: now),
        ] {
            #expect(MenuBarRouting.destination(of: .startCommitment, in: status) == .mainWindow)
        }
    }

    @Test func everyOtherEntryOpensTheSurfaceItNames() {
        #expect(MenuBarRouting.destination(of: .openRetreat, in: .idle) == .mainWindow)
        #expect(
            MenuBarRouting.destination(of: .finishSetup, in: .setupIncomplete) == .onboarding
        )
        // Setup finished between the menu being drawn and the click: the entry
        // lands on the window rather than on a flow with nothing left in it.
        #expect(MenuBarRouting.destination(of: .finishSetup, in: .idle) == .mainWindow)
        #expect(MenuBarRouting.destination(of: .openSettings, in: .idle) == .settings)
    }

    /// The flow beat is reachable from exactly one state, whichever entry asks
    /// for it — so no combination of menu state and stale click can produce a
    /// second Commitment.
    @Test func theActivationFlowIsReachableOnlyFromIdle() {
        let states: [EnforcementStatus] = [
            .setupIncomplete, .idle, .enforcementUnverified(.pathUnverified),
            .expired(endedAt: now),
        ] + activeStates

        for status in states {
            for intent in MenuBarIntent.allCases {
                let entersTheFlow =
                    MenuBarRouting.destination(of: intent, in: status) == .activationFlow
                #expect(!entersTheFlow || status.canStartCommitment)
            }
        }
    }

    // MARK: - The request the window picks up

    @Test func aRequestIsDeliveredOnceAndThenIsGone() throws {
        let router = MenuBarRouter()

        #expect(router.consume() == nil)

        router.request(.startCommitment)

        #expect(try #require(router.consume()) == .startCommitment)
        #expect(router.consume() == nil)
    }

    /// A person who clicks twice means the second thing.
    @Test func aSecondRequestReplacesOneThatHasNotBeenPickedUp() throws {
        let router = MenuBarRouter()

        router.request(.startCommitment)
        router.request(.openSettings)

        #expect(try #require(router.consume()) == .openSettings)
        #expect(router.consume() == nil)
    }
}

/// What launching at login means for what is on screen.
///
/// Launch-at-login is a *visibility* preference (ADR 0013, story 66), and a
/// Retreat that threw its main window in front of everything at every login
/// would be a different, worse preference than the one Settings describes.
@MainActor
struct LoginLaunchTests {
    @Test func openingRetreatYourselfShowsTheWindow() {
        #expect(
            LoginLaunch.ruling(cause: .userOpened, showsMenuBarExtra: true) == .showMainWindow
        )
        #expect(
            LoginLaunch.ruling(cause: .userOpened, showsMenuBarExtra: false) == .showMainWindow
        )
    }

    @Test func aLoginLaunchStaysInTheMenuBar() {
        #expect(
            LoginLaunch.ruling(cause: .loginItem, showsMenuBarExtra: true) == .stayInTheMenuBar
        )
    }

    /// With the menu bar extra hidden there would be no Retreat on screen at
    /// all, and an invisible app is not what "open at login" means.
    @Test func aLoginLaunchWithNoMenuBarExtraStillShowsTheWindow() {
        #expect(
            LoginLaunch.ruling(cause: .loginItem, showsMenuBarExtra: false) == .showMainWindow
        )
    }
}
