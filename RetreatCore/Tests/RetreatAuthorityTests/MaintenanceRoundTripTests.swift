import Foundation
import RetreatIPC
import Testing

extension DaemonXPCRoundTripTests {
    @Test func maintenanceExcludesOtherClientsAndActivation() async throws {
        let harness = Harness(clock: { self.activation })
        defer { harness.tearDown() }
        await harness.proveEnforcement(at: activation)
        let id = UUID()
        let client = harness.client
        try await client.maintenance(.reserve(id))
        try await client.maintenance(.reserve(id))
        await #expect(throws: DaemonError.self) {
            try await client.maintenance(.reserve(UUID()))
        }
        let payload = try request()
        await #expect(throws: DaemonError.self) {
            try await client.activate(payload)
        }
        try await client.maintenance(.finish(id))
        let active = try await client.activate(payload)
        #expect(active.isActive)
        #expect(active.lastCommandID != nil)
        await #expect(throws: DaemonError.self) {
            try await client.maintenance(.reserve(id))
        }
    }
}
