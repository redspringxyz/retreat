import Foundation
import Testing

@testable import RetreatIPC

/// Issue #79: an app that cannot read launchd's record can still read its *own*
/// launchd job, and knowing whether this bundle can supply the program that job
/// names is one of the two explanations for a background item that never answers.
///
/// The other explanation — the approval — comes from `SMAppService` and cannot be
/// staged in a test. This one can: it is a property list inside a directory.
@Suite("The daemon's own launchd job names a program this bundle can be checked for")
struct DaemonRegistrationProgramTests {
    /// A bundle-shaped directory carrying the launchd job, and optionally the
    /// program it names.
    /// The path the launchd job names since issue #82: through the daemon's
    /// app-like wrapper, which is what can carry its provisioning profile.
    static let wrappedProgram =
        "Contents/Library/Helpers/RetreatDaemon.app/Contents/MacOS/RetreatDaemon"

    static func stageBundle(
        bundleProgram: String? = wrappedProgram,
        withProgramOnDisk: Bool = true
    ) throws -> URL {
        let bundleURL = URL.temporaryDirectory
            .appending(path: "issue79-\(UUID().uuidString)")
            .appending(path: "Retreat.app")
        let jobDirectory = bundleURL.appending(path: "Contents/Library/LaunchDaemons")
        try FileManager.default.createDirectory(
            at: jobDirectory,
            withIntermediateDirectories: true
        )

        var job: [String: Any] = ["Label": RetreatDaemonService.launchDaemonLabel]
        if let bundleProgram { job["BundleProgram"] = bundleProgram }
        let data = try PropertyListSerialization.data(
            fromPropertyList: job,
            format: .xml,
            options: 0
        )
        try data.write(to: jobDirectory.appending(path: DaemonRegistration.plistName))

        if let bundleProgram, withProgramOnDisk {
            let programURL = bundleURL.appending(path: bundleProgram)
            try FileManager.default.createDirectory(
                at: programURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("#!/bin/sh\n".utf8).write(to: programURL)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: programURL.path
            )
        }

        return bundleURL
    }

    @Test("The program URL resolves BundleProgram against the app bundle")
    func theProgramURLGoesThroughTheWrapper() throws {
        let bundleURL = try Self.stageBundle()

        let programURL = try #require(DaemonRegistration.programURL(forAppAt: bundleURL))

        #expect(programURL.path == bundleURL.appending(path: Self.wrappedProgram).path)
        #expect(DaemonRegistration.programIsPresent(forAppAt: bundleURL))
    }

    /// The state an incomplete copy of Retreat is in: the job is there and names
    /// a program that is not. It is one of the two honest explanations for a
    /// daemon that never answers, and it must not be confused with the other.
    @Test("A job naming a program that is not on disk reports it absent")
    func aMissingProgramIsReportedAbsent() throws {
        let bundleURL = try Self.stageBundle(withProgramOnDisk: false)

        #expect(DaemonRegistration.programURL(forAppAt: bundleURL) != nil)
        #expect(DaemonRegistration.programIsPresent(forAppAt: bundleURL) == false)
    }

    @Test("A bundle with no job, or a job naming no program, answers nothing")
    func anUnreadableJobAnswersNothing() throws {
        let empty = URL.temporaryDirectory.appending(path: "issue79-none-\(UUID().uuidString)")
        #expect(DaemonRegistration.programURL(forAppAt: empty) == nil)
        #expect(DaemonRegistration.programIsPresent(forAppAt: empty) == false)

        let jobless = try Self.stageBundle(bundleProgram: nil)
        #expect(DaemonRegistration.programURL(forAppAt: jobless) == nil)
        #expect(DaemonRegistration.programIsPresent(forAppAt: jobless) == false)
    }

    /// A directory is not a program. `isExecutableFile` is the check rather than
    /// `fileExists` for exactly this reason — launchd execs a file.
    @Test("A directory where the program should be is not a present program")
    func aDirectoryIsNotAProgram() throws {
        let bundleURL = try Self.stageBundle(withProgramOnDisk: false)
        let programURL = try #require(DaemonRegistration.programURL(forAppAt: bundleURL))
        try FileManager.default.createDirectory(
            at: programURL,
            withIntermediateDirectories: true
        )

        #expect(DaemonRegistration.programIsPresent(forAppAt: bundleURL) == false)
    }
}
