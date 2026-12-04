import Foundation
import Testing
@testable import AXe

@Suite("Broker endpoint wire")
struct HIDBrokerWireTests {
    private let udid = "00000000-0000-0000-0000-000000000001"

    @Test("The input lease and quarantine record keep the v5 endpoint path")
    func wireVersion() throws {
        #expect(HIDBroker.protocolVersion == 5)
        let endpoint = try HIDBroker.endpointPath(simulatorUDID: udid,
            developerDirectory: "/Applications/Proof-Xcode.app/Contents/Developer")
        #expect(endpoint.hasSuffix("-v5.sock"))
    }
}
