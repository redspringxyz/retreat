import Foundation
import Observation
import RetreatCore
import RetreatIPC

/// The launch-at-login preference, as much of it as step 4 needs (ADR 0013,
/// stories 65–66).
///
/// A seam rather than the whole of ``SettingsModel`` because Done offers one
/// switch, and handing onboarding the object that can also start an uninstall
/// would be handing it more than it has any business with.
@MainActor
protocol LaunchAtLoginPreference: AnyObject {
    var launchesAtLogin: Bool { get set }

    /// Why the switch did not take, or `nil` when it did. macOS can refuse, and
    /// a switch left on after a refusal would be Retreat claiming something it
    /// has evidence is untrue.
    var loginItemProblem: String? { get }
}

extension SettingsModel: LaunchAtLoginPreference {}

/// A launch-at-login preference backed by nothing but itself, for previews and
/// tests. Off to begin with, as the shipping default is (ADR 0013, story 65).
@MainActor
@Observable
final class StubLaunchAtLogin: LaunchAtLoginPreference {
    var launchesAtLogin: Bool
    var loginItemProblem: String?

    init(launchesAtLogin: Bool = false, loginItemProblem: String? = nil) {
        self.launchesAtLogin = launchesAtLogin
        self.loginItemProblem = loginItemProblem
    }
}

/// The dismissal onboarding is handed, so the flow can end itself without
/// knowing what presented it.
///
/// A struct around the closure rather than a bare function parameter: a closure
/// held in a stored property is escaping by construction, where the parameter of
/// a function-typed property is not — and the factory that builds a flow has to
/// hand it something that outlives the call.
struct OnboardingDismissal {
    let close: () -> Void

    init(_ close: @escaping () -> Void) {
        self.close = close
    }
}

/// The three-step setup flow: Welcome → Allow in System Settings → Test, then
/// ready (ux-overhaul wireframes, ADR 0014, stories 27–28, 63, 88).
///
/// Everything the acceptance criteria call impossible lives here rather than in
/// the views, so it stays impossible whichever surface drives the flow:
///
/// * there is no method that advances past ``OnboardingStep/enforcementTest``
///   without ``EnforcementTestState/passed`` — no skip, no "continue anyway",
///   and no parameter that could become one;
/// * the step is *derived from detected state* on entry (``OnboardingResumption``)
///   and re-derived whenever a component stops being approved, so a stored
///   position can never outlive the thing it described;
/// * the flow finishing is not what lifts the setup gate. The gate reads the
///   daemon's own readiness, which only a passing end-to-end validation
///   establishes — this model cannot lift it by deciding to.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
@Observable
final class OnboardingModel {
    private(set) var step: OnboardingStep = .welcome
    private(set) var approvals = PrivilegedComponentApprovals()
    private(set) var test: EnforcementTestState = .notRun

    /// Where macOS's filter-content consent stands — the third checklist row.
    ///
    /// Tracked beside ``approvals`` rather than inside them because it is not a
    /// privileged component (see ``FilterConsentState``), but it gates the step
    /// the same way: the flow does not advance to the test until the daemon's
    /// configuration save has completed, which is what keeps the consent alert
    /// on step 2 — under the checklist that explains it — instead of over a
    /// running test (the fresh-install test failure every walkthrough hit).
    private(set) var consent: FilterConsentState = .notYetAsked

    /// The transient beat "Try again" leaves on the recovery panel, or `nil`
    /// when nothing has been asked lately.
    private(set) var recheck: ApprovalsRecheck?

    private let systemExtension: any SystemExtensionApproving
    private let backgroundItem: any BackgroundItemApproving
    private let filterConsent: any FilterConsentChecking
    private let enforcementTest: any EnforcementTesting
    private let settings: SystemSettingsOpening

    /// What the daemon says about enforcement. Read, never written: onboarding
    /// asks for a check and renders the verdict — the daemon is what decides
    /// (ADR 0013).
    private let enforcement: any EnforcementStatusSource

    /// Asks the app's status subscription for a fresh answer, so a pass reaches
    /// the window that is gated on it without either side polling.
    private let refreshEnforcement: @MainActor () async -> Void

    /// The one preference the ready state offers, or `nil` in a preview — the
    /// row is hidden rather than shown backed by nothing.
    private let launchAtLogin: (any LaunchAtLoginPreference)?

    private let onClose: () -> Void

    /// How long the "checked just now" beat stays on screen. Injected so a test
    /// can watch it go without waiting for it.
    private let recheckLinger: Duration

    /// How long the "Both approved" beat holds step 2 before advancing, so the
    /// screen doesn't vanish while someone is still looking at System Settings.
    /// `.zero` advances synchronously.
    private let approvedBeat: Duration

    /// Guards against asking macOS twice for the same thing on a redraw.
    private var hasRequestedApprovals = false
    private var isObservingSystemExtension = false

    /// Identifies the most recent Try again, so an earlier one's fade cannot
    /// clear a later one's beat.
    private var recheckGeneration = 0

    /// The recovery the beat was left on: the panel whose Try again was pressed.
    ///
    /// The beat's lifetime is tied to *this*, not to the rows moving. A row
    /// moving is what the button itself causes — `activate()` goes to
    /// `.requesting`, the row leaves the panel for `waiting`, and macOS's answer
    /// puts the same panel back a moment later — so clearing on any movement
    /// erased the beat milliseconds in and no linger could survive it (issue
    /// #59).
    private var recheckSubject: PrivilegedComponentRecovery?

    /// Identifies the most recent both-approved beat, so an approval revoked
    /// during the linger cancels the advance it scheduled.
    private var advanceGeneration = 0

    init(
        systemExtension: any SystemExtensionApproving,
        backgroundItem: any BackgroundItemApproving,
        filterConsent: any FilterConsentChecking,
        enforcementTest: any EnforcementTesting,
        enforcement: any EnforcementStatusSource,
        settings: SystemSettingsOpening = WorkspaceSystemSettings(),
        launchAtLogin: (any LaunchAtLoginPreference)? = nil,
        recheckLinger: Duration = .seconds(6),
        approvedBeat: Duration = .zero,
        refreshEnforcement: @escaping @MainActor () async -> Void = {},
        onClose: @escaping () -> Void = {}
    ) {
        self.recheckLinger = recheckLinger
        self.approvedBeat = approvedBeat
        self.systemExtension = systemExtension
        self.backgroundItem = backgroundItem
        self.filterConsent = filterConsent
        self.enforcementTest = enforcementTest
        self.enforcement = enforcement
        self.settings = settings
        self.launchAtLogin = launchAtLogin
        self.refreshEnforcement = refreshEnforcement
        self.onClose = onClose
    }

    // MARK: - Entering and resuming

    /// Whether the daemon is currently holding a passing, fresh end-to-end
    /// validation.
    ///
    /// Read off the same ``EnforcementStatus`` the window is gated on rather
    /// than kept here, so onboarding and the gate cannot disagree about whether
    /// setup is done (ui-spec §2 principle 6). Anything other than
    /// `setupIncomplete` means the daemon has proven the path — including the
    /// Degraded fail-open state, which is ticket 0011's surface to explain and
    /// not something onboarding should re-run a permission checklist over.
    var hasProvenEnforcement: Bool { enforcement.status != .setupIncomplete }

    /// Opens the flow at the step this Mac is actually at.
    ///
    /// Called every time onboarding appears — after a quit halfway through,
    /// after a component was turned off in System Settings last week, after a
    /// restart. Nothing about where the user got to last time is stored or
    /// consulted.
    ///
    /// `async` because the consent's first read is a daemon round trip, and it
    /// is awaited *before* the step is derived: a Mac whose daemon is holding
    /// the saved configuration must resume at the test, and deriving the step
    /// from a consent that merely has not been read yet would walk that Mac
    /// back through approvals it has (the detour the design doc rules out).
    /// Only asked when both components are approved — before that there is no
    /// daemon to ask, and the answer could not be granted anyway.
    func begin() async {
        applyComponents()
        if approvals.allAreApproved { await filterConsent.refresh() }
        consent = filterConsent.state
        step = OnboardingResumption.step(
            approvals: approvals,
            consentGranted: consent.isGranted,
            hasProvenEnforcement: hasProvenEnforcement
        )
        // A daemon already holding a passing check opens straight onto the
        // ready state — the pass is the daemon's, and re-proving what it
        // already holds would be ceremony.
        if step == .enforcementTest, hasProvenEnforcement { test = .passed }
        if step == .installAndAuthorize {
            requestApprovals()
            requestConsentIfReady()
        }
        observeSystemExtension()
    }

    /// Keeps the checklist live while onboarding is on screen.
    ///
    /// `SMAppService` has no change notification, so the background item is
    /// polled — and the consent has none either (the save's outcome lives in
    /// the daemon's readiness), so it is read on the same cadence. This is
    /// still live detection in the sense that matters: a row flips because
    /// macOS granted something, not because someone told Retreat they had.
    func watchApprovals(interval: Duration = .seconds(1)) async {
        while !Task.isCancelled {
            if approvals.allAreApproved { await filterConsent.refresh() }
            refreshApprovals()
            try? await Task.sleep(for: interval)
        }
    }

    /// Re-reads all three rows and lets the flow react.
    func refreshApprovals() {
        applyComponents()
        applyConsent(filterConsent.state)
        requestConsentIfReady()
    }

    private func applyComponents() {
        apply(systemExtension.approval, to: .systemExtension)
        apply(backgroundItem.approval, to: .backgroundItem)
    }

    private func observeSystemExtension() {
        guard !isObservingSystemExtension else { return }
        isObservingSystemExtension = true
        // macOS answers on its own queue, so the hop to the main actor is the
        // observer's job. Weakly held: onboarding is closed and released while
        // an activation request can still be outstanding.
        systemExtension.observeApproval { [weak self] approval in
            Task { @MainActor [weak self] in self?.apply(approval, to: .systemExtension) }
        }
    }

    /// Records one component's state and re-derives what follows from it.
    ///
    /// Two consequences, and both are the acceptance criteria in code: both
    /// components approved advances the step on its own, and a component that
    /// *stops* being approved sends the flow back to step 2 and discards the
    /// earlier pass. A verdict established against components that are no
    /// longer approved does not describe this Mac any more, and keeping it
    /// would be Retreat resting on evidence it knows is out of date.
    private func apply(_ approval: PrivilegedComponentApproval, to component: PrivilegedComponent) {
        guard approvals[component] != approval else { return }
        approvals[component] = approval
        retireRecheckIfItsPanelIsGone()

        if approvals.allAreApproved {
            // The moment the second component lands is the moment the daemon
            // can save the filter configuration — asking now is what puts
            // macOS's consent alert on this step instead of over the test.
            requestConsentIfReady()
            if step == .installAndAuthorize, consent.isGranted { advanceAfterApprovedBeat() }
        } else {
            // An approval going away cancels any advance the beat scheduled.
            advanceGeneration += 1
            if step > .installAndAuthorize {
                step = .installAndAuthorize
                test = .notRun
                hasRequestedApprovals = false
                requestApprovals()
            }
        }
    }

    /// Records the consent's state and lets the flow react, by the same rules
    /// the component rows keep: the last grant landing advances the step, and
    /// a grant that goes away sends the flow back and discards the pass.
    ///
    /// Only a transition *from* granted is a loss. `notYetAsked` moving to
    /// `waiting` is the flow's own request going out — on a proven Mac resumed
    /// straight onto the ready state, treating it as a loss would bounce that
    /// Mac back to step 2 on the first watch tick.
    private func applyConsent(_ state: FilterConsentState) {
        guard consent != state else { return }
        let wasGranted = consent.isGranted
        consent = state

        if state.isGranted {
            if step == .installAndAuthorize, approvals.allAreApproved {
                advanceAfterApprovedBeat()
            }
            // The save completing is what a test stuck on "didn't switch on"
            // was waiting for, so it re-runs itself rather than asking for a
            // press of Try Again (the fresh-install failure every walkthrough
            // hit). Only that obstacle: the save's completion is evidence
            // about arming, and re-running on it for any other cause would be
            // a retry nothing new justifies.
            if step == .enforcementTest, test.obstacle == .filterNotArmed {
                Task { @MainActor [weak self] in await self?.runEnforcementTest() }
            }
        } else if wasGranted {
            advanceGeneration += 1
            if step > .installAndAuthorize {
                step = .installAndAuthorize
                test = .notRun
                hasRequestedApprovals = false
                requestApprovals()
                requestConsentIfReady()
            }
        }
    }

    /// Asks the daemon to save the filter configuration, once there is a
    /// daemon to ask and an approved extension to save for.
    ///
    /// Idempotent: the source only acts on a consent that has not been asked
    /// for, so the watch loop and the approval observer can both call this
    /// without macOS being asked twice.
    private func requestConsentIfReady() {
        guard step >= .installAndAuthorize else { return }
        guard approvals.allAreApproved, !consent.isGranted else { return }
        filterConsent.requestConsent()
        // The request moving the source to waiting is part of this same
        // change, not something the next tick should discover.
        applyConsent(filterConsent.state)
    }

    /// Whether step 2 is holding its brief "All approved" beat.
    var isShowingAllApproved: Bool {
        step == .installAndAuthorize && approvals.allAreApproved && consent.isGranted
    }

    /// Advances to the test after the all-approved beat — long enough to see
    /// the last row flip, short enough not to read as a stall.
    private func advanceAfterApprovedBeat() {
        advanceGeneration += 1
        guard approvedBeat > .zero else {
            step = .enforcementTest
            return
        }
        let generation = advanceGeneration
        let beat = approvedBeat
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: beat)
            guard let self, self.advanceGeneration == generation else { return }
            guard self.step == .installAndAuthorize, self.approvals.allAreApproved,
                self.consent.isGranted
            else { return }
            self.step = .enforcementTest
        }
    }

    // MARK: - Step 1 · Welcome

    func continueFromWelcome() {
        guard step == .welcome else { return }
        step = .installAndAuthorize
        requestApprovals()
    }

    // MARK: - Step 2 · Install & authorize

    /// Asks macOS for both approvals. Safe to call again: an activation request
    /// for an already-active extension is a no-op, and registration is skipped
    /// when the daemon is already registered.
    func requestApprovals() {
        guard !hasRequestedApprovals else { return }
        hasRequestedApprovals = true
        systemExtension.requestApproval()
        backgroundItem.requestApproval()
        refreshApprovals()
    }

    var rows: [PrivilegedComponentRow] {
        approvals.all.map { PrivilegedComponentRow(component: $0.component, approval: $0.approval) }
    }

    /// The third row: where macOS's filter-content consent stands.
    var consentRow: FilterConsentRow { FilterConsentRow(state: consent) }

    /// Whether the help disclosure offers the consent re-ask — only while the
    /// consent is the one thing the step is waiting on, which is the only time
    /// Don't Allow can be what is holding it there.
    var offersConsentRetry: Bool {
        step == .installAndAuthorize && approvals.allAreApproved && consent == .waiting
            && recovery == nil
    }

    /// Asks macOS to show the filter-content alert again — the way back from
    /// Don't Allow, which leaves no switch in System Settings to flip. Like
    /// "Try again", a convenience and never an assertion: nothing here can
    /// mark the consent granted.
    func askForFilterConsentAgain() {
        guard offersConsentRetry else { return }
        filterConsent.askAgain()
    }

    /// The recovery panel to show in place of the checklist body, or `nil` when
    /// nothing is stuck.
    var recovery: PrivilegedComponentRecovery? {
        approvals.firstNeedingRecovery.map {
            PrivilegedComponentRecovery(component: $0.component, obstacle: $0.obstacle)
        }
    }

    /// The pane the step's persistent deep link opens, or `nil` when there is no
    /// pane worth opening.
    ///
    /// A shown recovery decides it, including deciding that no pane can help: an
    /// app outside `/Applications` is fixed in the Finder, and a footer that
    /// went on offering System Settings would be sending someone to look for a
    /// switch that is not there — which is where the person in issue #55 spent
    /// their walkthrough. With nothing stuck, the pane is the one both approvals
    /// live in on macOS 15.
    var settingsDestination: SystemSettingsDestination? {
        guard let recovery else { return .loginItemsAndExtensions }
        return recovery.destination
    }

    /// Whether the step offers the deep link at all.
    var offersSystemSettings: Bool { settingsDestination != nil }

    func openSystemSettings() {
        guard let settingsDestination else { return }
        settings.open(settingsDestination)
    }

    /// The recovery panel's second action. It asks macOS again — detection
    /// never stopped, so this is a convenience rather than the mechanism.
    ///
    /// It also leaves a mark, which is the whole of the fix for issue #55's
    /// silent button: pressing it now says what happened, including when what
    /// happened is "macOS said the same thing". The mark is a report, never an
    /// approval — nothing here can flip a row.
    func tryApprovalsAgain() {
        let before = approvals
        // The panel the press belongs to, read before the re-request can move
        // anything: it is what the beat is about, and what decides how long the
        // beat has left.
        let panel = recovery
        hasRequestedApprovals = false
        requestApprovals()
        acknowledgeRecheck(changed: approvals != before, on: panel)
    }

    private func acknowledgeRecheck(changed: Bool, on panel: PrivilegedComponentRecovery?) {
        recheck = changed ? .answerChanged : .answerUnchanged
        recheckSubject = panel
        recheckGeneration += 1
        let generation = recheckGeneration
        let linger = recheckLinger

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: linger)
            guard let self, self.recheckGeneration == generation else { return }
            self.recheck = nil
            self.recheckSubject = nil
        }
    }

    /// Drops the beat once the panel it was left on is not the panel on screen.
    ///
    /// Three things end it, and a row merely moving is not among them: the
    /// component it was about becoming approved, a *different* recovery taking
    /// the panel's place, and the linger running out. Anything else — including
    /// the trip through ``PrivilegedComponentApproval/waiting`` that asking macOS
    /// again causes, which ends where it started — leaves the beat where a person
    /// can still read it (issue #59).
    ///
    /// It stays a report throughout. Nothing here can flip a row, and a beat
    /// whose panel is gone says nothing to anybody: the view draws it inside the
    /// recovery panel or not at all.
    private func retireRecheckIfItsPanelIsGone() {
        guard recheck != nil else { return }
        guard let subject = recheckSubject else {
            // Asked with nothing stuck. There is no panel for it to belong to.
            recheck = nil
            return
        }

        let componentIsApproved = approvals[subject.component].isApproved
        let anotherPanelIsShowing = recovery.map { $0 != subject } ?? false
        if componentIsApproved || anotherPanelIsShowing {
            recheck = nil
            recheckSubject = nil
        }
    }

    // MARK: - Step 3 · End-to-end test

    /// Runs the test when arriving at the step with no verdict yet.
    ///
    /// The step runs it rather than offering a button, because there is nothing
    /// to decide: ADR 0014 requires the proof, and asking someone to press
    /// "start" on a mandatory check is ceremony.
    func runEnforcementTestIfNeeded() async {
        guard step == .enforcementTest, test == .notRun else { return }
        await runEnforcementTest()
    }

    /// Runs, or re-runs, the end-to-end test. The only action a did-not-pass
    /// offers besides going back to the approvals (ADR 0014: retry, never skip).
    func runEnforcementTest() async {
        guard step == .enforcementTest, !test.isRunning else { return }
        test = .running
        let outcome = await enforcementTest.runEnforcementTest()
        test = outcome.state

        // A pass belongs to the daemon's readiness, not to this flow. Asking
        // the window's subscription for a fresh answer is how the setup gate
        // lifts — this model has no way to lift it directly, which is the point.
        if test.didPass { await refreshEnforcement() }
    }

    /// Back to the checklist from a did-not-pass whose cause is an approval.
    /// Not a way *past* the step — the test still has to pass.
    func reviewApprovals() {
        guard step == .enforcementTest else { return }
        step = .installAndAuthorize
        test = .notRun
        // Returning by hand is not the both-approved moment: no scheduled
        // advance may bounce the checklist straight back to the test.
        advanceGeneration += 1
    }

    /// Whether the did-not-pass offers the quieter route back to step 2 beside
    /// the retry.
    var offersApprovalReview: Bool {
        test.obstacle?.pointsAtAnApproval ?? false
    }

    /// The one gate between the test and the rest of the product.
    var canFinish: Bool { step == .enforcementTest && test.didPass }

    // MARK: - Ready

    /// Whether the ready state shows the open-at-login row.
    var offersLaunchAtLogin: Bool { launchAtLogin != nil }

    /// Off by default and never turned on by onboarding itself (ADR 0013,
    /// story 65). Reads and writes the same preference Settings does, so the
    /// two surfaces cannot disagree about it.
    var launchesAtLogin: Bool {
        get { launchAtLogin?.launchesAtLogin ?? false }
        set { launchAtLogin?.launchesAtLogin = newValue }
    }

    /// What macOS said when it refused the preference, if it did.
    var launchAtLoginProblem: String? { launchAtLogin?.loginItemProblem }

    /// Hands off to the Idle main window.
    ///
    /// Reachable only through a passing test or a daemon that is already
    /// holding one — the ready state is the passed test, not a separate step.
    func finish() {
        guard canFinish else { return }
        onClose()
    }

    // MARK: - Leaving

    /// Puts onboarding down without finishing it.
    ///
    /// Not a skip: the setup gate is untouched, no Commitment can be started,
    /// and reopening resumes from what is true then. Refusing to let someone
    /// close a window would be a different product.
    func close() {
        onClose()
    }
}

extension OnboardingModel: Identifiable {
    /// One onboarding flow at a time, so the object's own identity is identity
    /// enough for the sheet that presents it.
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}
