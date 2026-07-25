import Foundation
import RetreatCore

/// A domain fixture. Traps rather than returning an optional so tests read as
/// specifications.
func domain(_ name: String) -> Domain {
    guard let domain = Domain(name) else {
        preconditionFailure("test fixture is not a valid domain: \(name)")
    }
    return domain
}

/// A throwaway directory standing in for
/// `~/Library/Application Support/Retreat/`, removed when the test ends.
final class StoreDirectory {
    let url: URL

    init() throws {
        url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("RetreatStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func file(_ name: String) -> URL {
        url.appendingPathComponent(name)
    }

    func contents(of name: String) throws -> Data {
        try Data(contentsOf: file(name))
    }

    func write(_ text: String, to name: String) throws {
        try Data(text.utf8).write(to: file(name))
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: file(name).path)
    }

    /// Every file the store has left in the directory.
    var fileNames: [String] {
        let names =
            (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.sorted()
    }
}
