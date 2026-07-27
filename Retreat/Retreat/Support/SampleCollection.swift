#if DEBUG

import Foundation
import RetreatCore
import RetreatIPC
import RetreatStorage

/// Throwaway collections and Commitment states for SwiftUI previews and unit
/// tests. Debug-only: none of this ships.
///
/// Every store lives in its own temporary directory, so nothing here can touch
/// the user's real collection.
@MainActor
enum SampleCollection {
    static func emptyStore() -> CollectionStore {
        CollectionStore(directory: temporaryDirectory())
    }

    /// The wireframe's collection: three Groups, a Website in two of them, and
    /// an ungrouped Website that All Websites still includes (ADR 0003).
    static func populatedStore() -> CollectionStore {
        let store = emptyStore()
        let social = store.createGroup(named: "Social")
        let news = store.createGroup(named: "News")
        let video = store.createGroup(named: "Video")

        add("reddit.com", to: [social], in: store)
        add("instagram.com", to: [social], in: store)
        add("news.ycombinator.com", to: [news], in: store)
        add("theverge.com", to: [news], in: store)
        add("youtube.com", to: [video, social], in: store)
        add("twitch.tv", to: [video], in: store)
        add("twitter.com", to: [], in: store)
        add("old.reddit.com", to: [], in: store)
        return store
    }

    // MARK: - Commitment states

    /// How much Scope a sample Commitment carries.
    enum ScopeSize {
        /// The Social Websites of ``populatedStore()``.
        case small
        /// Enough to make the status card's "show the whole Scope" affordance
        /// worth looking at.
        case large

        var domains: Set<Domain> {
            switch self {
            case .small:
                Set(["reddit.com", "instagram.com", "youtube.com"].compactMap(Domain.init))
            case .large:
                Set(
                    [
                        "reddit.com", "instagram.com", "youtube.com", "twitter.com", "twitch.tv",
                        "theverge.com", "news.ycombinator.com", "facebook.com", "tiktok.com",
                        "linkedin.com", "tumblr.com", "pinterest.com",
                    ].compactMap(Domain.init)
                )
            }
        }
    }

    /// One active Commitment as the daemon would report it.
    static func activeStatus(
        health: CommitmentHealth = .healthy,
        reason: DegradedReason = .pathUnverified,
        remaining: TimeInterval = 90 * 60,
        activatedAt: Date = .now.addingTimeInterval(-30 * 60),
        observedAt: Date = .now,
        scopeSize: ScopeSize = .small,
        scopeGeneration: Int = 1
    ) -> DaemonStatus {
        DaemonStatus(
            observedAt: observedAt,
            commitment: .active(
                ActiveCommitmentStatus(
                    activatedAt: activatedAt,
                    scopeGeneration: scopeGeneration,
                    scope: scopeSize.domains,
                    remainingDuration: remaining,
                    projectedEndTime: ProjectedEndTime(
                        projectingFrom: observedAt,
                        remainingDuration: remaining
                    ),
                    latestPermittedEndTime: ActivationBoundary(activatedAt: activatedAt)
                        .latestPermittedEndTime,
                    health: health
                )
            ),
            enforcement: health == .degraded ? .degraded(reason) : .healthy,
            readiness: validatedReadiness(asOf: observedAt)
        )
    }

    /// A readiness report that permits activation, for the states that only
    /// make sense on a Mac where setup has passed.
    static func validatedReadiness(asOf now: Date = .now) -> EnforcementReadinessReport {
        EnforcementReadinessReport(
            filterConfigurationIsEnabled: true, validation: .passed, validatedAt: now)
    }

    /// The fail-open pair: no Commitment running, and enforcement unverified.
    /// Not a healthy idle Mac (ADR 0018, stories 69–70).
    static func unverifiedStatus(
        reason: DegradedReason = .failedOpen,
        observedAt: Date = .now
    ) -> DaemonStatus {
        DaemonStatus(
            observedAt: observedAt,
            commitment: .idle,
            enforcement: .degraded(reason),
            readiness: validatedReadiness(asOf: observedAt)
        )
    }

    /// A Commitment as a presentation surface holds it.
    static func commitment(
        health: CommitmentHealth = .healthy,
        reason: DegradedReason = .pathUnverified,
        remaining: TimeInterval = 90 * 60,
        activatedAt: Date = .now.addingTimeInterval(-30 * 60),
        observedAt: Date = .now,
        scopeSize: ScopeSize = .small
    ) -> ObservedCommitment {
        let status = activeStatus(
            health: health,
            reason: reason,
            remaining: remaining,
            activatedAt: activatedAt,
            observedAt: observedAt,
            scopeSize: scopeSize
        )
        guard case .active(let active) = status.commitment else {
            preconditionFailure("activeStatus always reports an active Commitment")
        }
        return ObservedCommitment(
            status: active,
            observedAt: observedAt,
            enforcement: status.enforcement
        )
    }

    // MARK: - Hard states

    /// Every Degraded variant a surface can be handed: the three reasons the
    /// daemon states, plus the `nil` it never sends but a hand-built value can,
    /// across both subjects. One definition, so a sweep cannot quietly cover
    /// fewer variants than it claims to.
    static var everyDegradedPresentation: [DegradedPresentation] {
        let reasons: [DegradedReason?] = [nil] + DegradedReason.allCases.map { $0 }
        return DegradedSubject.allCases.flatMap { subject in
            reasons.map { DegradedPresentation.describing($0, subject: subject) }
        }
    }

    /// Every notification Retreat can ever send (ui-spec §14).
    static var everyNotification: [RetreatNotification] {
        DegradedReason.allCases.map { .becameDegraded($0) } + [.commitmentEnded]
    }

    // MARK: - Models

    static func viewModel(
        store: CollectionStore,
        status: EnforcementStatus = .idle
    ) -> CollectionViewModel {
        CollectionViewModel(store: store, enforcement: StubEnforcementStatusSource(status: status))
    }

    /// An ``ActiveCommitmentModel`` already holding a running Commitment, for
    /// the status-card and strengthen previews.
    static func activeModel(
        health: CommitmentHealth = .healthy,
        reason: DegradedReason = .pathUnverified,
        scopeSize: ScopeSize = .small,
        projectionMovedLater: Bool = false,
        atActivationBoundary: Bool = false,
        store: CollectionStore? = nil
    ) -> ActiveCommitmentModel {
        let store = store ?? populatedStore()
        let authority = StubCommitmentAuthorityClient()
        let model = ActiveCommitmentModel(authority: authority, collection: store)

        let observedAt = Date.now
        if atActivationBoundary {
            // Activated nearly 24 hours ago with the whole remainder still to
            // run: the End Time already sits on the boundary, so there is no
            // extension left to offer.
            let activatedAt = observedAt.addingTimeInterval(-23 * 3600)
            model.apply(
                activeStatus(
                    health: health,
                    reason: reason,
                    remaining: 3600,
                    activatedAt: activatedAt,
                    observedAt: observedAt,
                    scopeSize: scopeSize
                )
            )
        } else {
            let activatedAt = observedAt.addingTimeInterval(-30 * 60)
            if projectionMovedLater {
                // A push from before the Mac was shut down, then one from after
                // it came back: same remaining duration, much later End Time.
                model.apply(
                    activeStatus(
                        remaining: 90 * 60,
                        activatedAt: activatedAt,
                        observedAt: observedAt.addingTimeInterval(-8 * 3600),
                        scopeSize: scopeSize
                    )
                )
            }
            model.apply(
                activeStatus(
                    health: health,
                    reason: reason,
                    remaining: 90 * 60,
                    activatedAt: activatedAt,
                    observedAt: observedAt,
                    scopeSize: scopeSize
                )
            )
        }
        return model
    }

    /// An ``ActiveCommitmentModel`` showing the quiet end-of-Commitment moment.
    static func expiredModel() -> ActiveCommitmentModel {
        let model = ActiveCommitmentModel(
            authority: StubCommitmentAuthorityClient(),
            collection: populatedStore()
        )
        let endedAt = Date.now
        model.apply(
            DaemonStatus(
                observedAt: endedAt,
                commitment: .expired(endedAt: endedAt),
                readiness: validatedReadiness(asOf: endedAt)
            )
        )
        return model
    }

    private static func add(_ name: String, to groups: [Group], in store: CollectionStore) {
        guard let domain = Domain(name) else { return }
        store.addWebsite(domain: domain)
        try? store.setGroups(Set(groups.map(\.id)), forWebsite: domain)
    }

    private static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("RetreatSampleCollections", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }
}

#endif
