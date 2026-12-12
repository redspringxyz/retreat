import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import RetreatAuthority

/// Story 61 and ADR 0001: the supported uninstaller refuses to remove
/// enforcement components during a Commitment — and the refusal lives in the
/// privileged process, not in the user interface that can be walked around.
@Suite("The privileged uninstaller refuses during a Commitment (ADR 0001)")
struct PrivilegedUninstallTests {
    /// Records what it was asked to unload, and can be told to fail.
    final class RecordingJobs: PrivilegedJobUnloading, @unchecked Sendable {
        private let lock = NSLock()
        private var _asked: [String] = []
        let failure: String?

        init(failure: String? = nil) { self.failure = failure }

        var asked: [String] { lock.withLock { _asked } }

        func unload(label: String) -> String? {
            lock.withLock { _asked.append(label) }
            return failure
        }
    }

    /// A throwaway copy of everything the uninstaller removes.
    struct Sandbox {
        let root: URL
        let locations: PrivilegedUninstall.Locations

        init() throws {
            root = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("retreat-uninstall-\(UUID().uuidString)")
            let state = root.appendingPathComponent("Application Support/Retreat")
            try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
            try DurableCommitmentStore.file(directory: state).record(
                CommitmentCheckpoint(state: .idle, writtenAt: .now))
            try Data("{}".utf8).write(
                to: state.appendingPathComponent("enforcement-directive.json")
            )
            let plist = root.appendingPathComponent("LaunchDaemons/retreat.plist")
            try FileManager.default.createDirectory(
                at: plist.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("<plist/>".utf8).write(to: plist)

            locations = PrivilegedUninstall.Locations(
                stateDirectory: state,
                developmentLaunchDaemonPlist: plist,
                // Both deliberately never created: the supported install has no
                // file here, and "not present" must not read as a failure.
                developmentHelperBundle: root.appendingPathComponent(
                    "PrivilegedHelperTools/x.app"
                ),
                legacyDevelopmentHelperBinary: root.appendingPathComponent(
                    "PrivilegedHelperTools/x"
                )
            )
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }

        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    }

    static func refusal(endingIn seconds: TimeInterval) -> UninstallRuling {
        .refused(
            .commitmentActive(endsAt: ProjectedEndTime(date: .now.addingTimeInterval(seconds))))
    }

    // MARK: - The refusal

    @Test("A refused uninstall removes nothing at all")
    func refusedUninstallTouchesNothing() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        let jobs = RecordingJobs()

        let report = PrivilegedUninstall(locations: sandbox.locations, jobs: jobs)
            .perform(given: Self.refusal(endingIn: 3600))

        #expect(report.wasRefused)
        #expect(report.steps.isEmpty)
        #expect(report.exitCode == 3)
        #expect(jobs.asked.isEmpty, "a refused uninstall must not even stop the daemon")
        #expect(sandbox.exists(sandbox.locations.stateDirectory))
        #expect(sandbox.exists(sandbox.locations.developmentLaunchDaemonPlist))
    }

    @Test("An unreadable enforcement state refuses rather than assuming idle")
    func unknownStateRefuses() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }

        let report = PrivilegedUninstall(locations: sandbox.locations, jobs: RecordingJobs())
            .perform(given: .refused(.enforcementStateUnknown))

        #expect(report.refusal == .enforcementStateUnknown)
        #expect(sandbox.exists(sandbox.locations.stateDirectory))
    }

    // MARK: - The permitted path

    @Test("A permitted uninstall stops the daemon and removes the root-owned state")
    func permittedUninstallRemovesEverything() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        let jobs = RecordingJobs()

        let report = PrivilegedUninstall(locations: sandbox.locations, jobs: jobs)
            .perform(given: .mayUninstall)

        #expect(jobs.asked == [RetreatDaemonService.launchDaemonLabel])
        #expect(!sandbox.exists(sandbox.locations.stateDirectory))
        #expect(!sandbox.exists(sandbox.locations.developmentLaunchDaemonPlist))
        #expect(report.isComplete)
        #expect(report.exitCode == 0)
    }

    /// The daemon is stopped *before* the directory is emptied, so nothing is
    /// rewriting the checkpoint as it goes.
    @Test("The daemon is stopped before its state is removed")
    func theDaemonIsStoppedFirst() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }

        let report = PrivilegedUninstall(locations: sandbox.locations, jobs: RecordingJobs())
            .perform(given: .mayUninstall)

        #expect(report.steps.first?.item == RetreatDaemonService.launchDaemonLabel)
    }

    @Test("Something that was never installed is not a failure")
    func absentItemsAreNotFailures() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }

        let report = PrivilegedUninstall(locations: sandbox.locations, jobs: RecordingJobs())
            .perform(given: .mayUninstall)

        for absent in [
            sandbox.locations.developmentHelperBundle,
            sandbox.locations.legacyDevelopmentHelperBinary,
        ] {
            let helper = try #require(report.steps.first { $0.item == absent.path })
            #expect(helper.outcome == .notPresent)
        }
        #expect(report.isComplete)
    }

    @Test("A job that will not stop is reported, not swallowed")
    func aFailedUnloadIsReported() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        let jobs = RecordingJobs(failure: "Operation not permitted")

        let report = PrivilegedUninstall(locations: sandbox.locations, jobs: jobs)
            .perform(given: .mayUninstall)

        #expect(!report.isComplete)
        #expect(report.exitCode == 4)
        #expect(report.steps.count == 1)
        #expect(FileManager.default.fileExists(atPath: sandbox.locations.stateDirectory.path))
        #expect(report.steps.first?.outcome == .failed(reason: "Operation not permitted"))
    }

    // MARK: - Reading the ruling out of the durable record

    @Test("A recovered active Commitment refuses, however old the record is")
    func aRecoveredCommitmentRefuses() throws {
        let store = DurableCommitmentStore.inMemory()
        let commitment = Commitment(
            activatedAt: .now.addingTimeInterval(-7200),
            duration: CommitmentDuration.hours(2)!,
            scope: Scope(domains: [Domain("reddit.com")!])
        )
        try store.record(
            CommitmentCheckpoint(
                state: .active(commitment),
                writtenAt: .now.addingTimeInterval(-7200)
            )
        )

        let ruling = PrivilegedUninstall.rulingFromDurableState(store)

        #expect(ruling.isRefused)
    }

    @Test("An idle record permits")
    func anIdleRecordPermits() throws {
        let store = DurableCommitmentStore.inMemory()
        try store.record(CommitmentCheckpoint(state: .idle, writtenAt: .now))

        #expect(PrivilegedUninstall.rulingFromDurableState(store) == .mayUninstall)
    }

    @Test("A Mac that has never run a Commitment permits")
    func noRecordPermits() {
        #expect(PrivilegedUninstall.rulingFromDurableState(.inMemory()) == .mayUninstall)
    }

    /// The opposite of the daemon's start-up ladder, and deliberately so.
    @Test("Records that cannot be read refuse")
    func unreadableRecordsRefuse() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("retreat-corrupt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for name in [
            FileCommitmentCheckpointStore.currentFileName,
            FileCommitmentCheckpointStore.lastKnownGoodFileName,
        ] {
            try Data("not a checkpoint".utf8)
                .write(to: directory.appendingPathComponent(name))
        }

        let ruling = PrivilegedUninstall.rulingFromDurableState(.file(directory: directory))

        #expect(ruling == .refused(.enforcementStateUnknown))
    }

    // MARK: - A daemon that does not answer (issue #76)

    /// A daemon that accepts the connection and answers nothing — the shape a
    /// Mach service takes when launchd has it registered but the daemon cannot
    /// spawn. Every reply block is kept, and none is ever called.
    final class SilentDaemon: NSObject, RetreatDaemonXPCProtocol, NSXPCListenerDelegate,
        @unchecked Sendable
    {
        private let lock = NSLock()
        private var held: [DaemonReply] = []

        func listener(
            _ listener: NSXPCListener,
            shouldAcceptNewConnection connection: NSXPCConnection
        ) -> Bool {
            connection.exportedInterface = .retreatDaemon()
            connection.exportedObject = self
            connection.remoteObjectInterface = .retreatDaemonClient()
            connection.resume()
            return true
        }

        private func take(_ reply: @escaping DaemonReply) { lock.withLock { held.append(reply) } }

        func maintenance(request: Data, reply: @escaping DaemonReply) { take(reply) }
        func status(reply: @escaping DaemonReply) { take(reply) }
        func activate(request: Data, reply: @escaping DaemonReply) { take(reply) }
        func strengthen(request: Data, reply: @escaping DaemonReply) { take(reply) }
        func extend(request: Data, reply: @escaping DaemonReply) { take(reply) }
        func subscribeToStatusChanges(reply: @escaping DaemonReply) { take(reply) }
        func validateEnforcement(reply: @escaping DaemonReply) { take(reply) }
        func acknowledgeExpiry(reply: @escaping DaemonReply) { take(reply) }
        func armFilterConfiguration(reply: @escaping DaemonReply) { take(reply) }
        func announceUserInterface(reply: @escaping DaemonReply) { take(reply) }
    }

    /// `uninstallThenExit`'s decision, over a real connection to a daemon that
    /// never answers: ask the live authority first, and when it does not answer,
    /// let the root-owned record decide.
    private func rulingAgainstASilentDaemon(
        store: DurableCommitmentStore
    ) async -> UninstallRuling {
        let daemon = SilentDaemon()
        let listener = NSXPCListener.anonymous()
        listener.delegate = daemon
        listener.resume()
        defer { listener.invalidate() }

        let client = XPCCommitmentAuthorityClient(
            endpoint: .anonymous(listener.endpoint),
            codeSigningRequirement: nil,
            deadlines: .uninstaller,
            wait: { _ in }
        )
        defer { client.close() }

        if let status = try? await client.status() {
            return UninstallGate.ruling(for: status)
        }
        return PrivilegedUninstall.rulingFromDurableState(store)
    }

    /// The hang in issue #76: the uninstaller's opening `status()` never
    /// returned, so the fallback that exists for exactly this case could not be
    /// reached. It is reached now, and it is the record that answers.
    @Test("A daemon that never answers hands the ruling to the record", .timeLimit(.minutes(1)))
    func aSilentDaemonHandsTheRulingToTheRecord() async throws {
        let store = DurableCommitmentStore.inMemory()
        try store.record(CommitmentCheckpoint(state: .idle, writtenAt: .now))

        #expect(await rulingAgainstASilentDaemon(store: store) == .mayUninstall)
    }

    /// And the record is not a way *round* the refusal: stopping the daemon, or
    /// breaking it, leaves the Commitment it wrote down still refusing (story
    /// 61).
    @Test("Silence plus a running Commitment on disk still refuses", .timeLimit(.minutes(1)))
    func aSilentDaemonWithACommitmentOnDiskStillRefuses() async throws {
        let store = DurableCommitmentStore.inMemory()
        let commitment = Commitment(
            activatedAt: .now,
            duration: CommitmentDuration.hours(2)!,
            scope: Scope(domains: [Domain("reddit.com")!])
        )
        try store.record(CommitmentCheckpoint(state: .active(commitment), writtenAt: .now))

        #expect(await rulingAgainstASilentDaemon(store: store).isRefused)
    }
}

extension PrivilegedUninstallTests {
    @Test("An offline uninstall cannot cross another operation’s live reservation")
    func offlineLeaseHandoff() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        let store = DurableCommitmentStore.file(directory: sandbox.locations.stateDirectory)
        let owner = UUID()
        let authority = CommitmentAuthority(durableState: store)
        _ = try await authority.maintenance(.reserve(owner))
        let jobs = RecordingJobs()
        let uninstaller = PrivilegedUninstall(locations: sandbox.locations, jobs: jobs)
        #expect(uninstaller.perform(given: .mayUninstall).wasRefused)
        #expect(uninstaller.perform(given: .mayUninstall, reservationID: UUID()).wasRefused)
        #expect(jobs.asked.isEmpty)
        #expect(uninstaller.perform(given: .mayUninstall, reservationID: owner).isComplete)
    }

    @Test("A surviving idle copy cannot establish permission to delete")
    func tornIdleRecord() throws {
        let current = FaultInjectingCheckpointStore()
        let store = DurableCommitmentStore(
            current: current, lastKnownGood: InMemoryCommitmentCheckpointStore())
        try store.record(.init(state: .idle, writtenAt: .now))
        current.inject(.unreadable)
        #expect(
            PrivilegedUninstall.rulingFromDurableState(store) == .refused(.enforcementStateUnknown))
    }

    @Test("Offline expiry evidence is specific to a single boot")
    func provenDeadline() async throws {
        let source = FakeMonotonicTimeSource(secondsSinceOrigin: 50)
        let store = DurableCommitmentStore.inMemory()
        let authority = CommitmentAuthority(
            durableState: store, monotonicTimeSource: source, bootID: "A")
        _ = try await authority.activateForTesting(TimingFixture.request(seconds: 10))
        #expect(
            PrivilegedUninstall.rulingFromDurableState(store, continuousSeconds: 60, bootID: "A")
                == .mayUninstall)
        #expect(
            PrivilegedUninstall.rulingFromDurableState(store, continuousSeconds: 60, bootID: "B")
                .isRefused)
    }

    @Test("A late activation before the job exits preserves the durable records")
    func recheckAfterJobExit() throws {
        struct FinishingJob: PrivilegedJobUnloading {
            let store: DurableCommitmentStore
            let commitment: Commitment
            func unload(label: String) -> String? {
                do {
                    try store.record(
                        .init(state: .active(commitment), writtenAt: .now, sequence: 1))
                    return nil
                } catch {
                    return "Could not simulate a late activation"
                }
            }
        }
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        let store = DurableCommitmentStore.file(directory: sandbox.locations.stateDirectory)
        let job = FinishingJob(
            store: store,
            commitment: Commitment(
                activatedAt: .now, duration: CommitmentDuration.hours(1)!,
                scope: Scope(domains: [Domain("example.com")!])))
        let result = PrivilegedUninstall(locations: sandbox.locations, jobs: job).perform(
            given: .mayUninstall)
        #expect(result.wasRefused)
        #expect(result.steps.count == 1)
        #expect(store.recover().checkpoint?.state.activeCommitment != nil)
        #expect(sandbox.exists(sandbox.locations.developmentLaunchDaemonPlist))
    }
}
