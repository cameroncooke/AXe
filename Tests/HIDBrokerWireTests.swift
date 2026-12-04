import Foundation
import Testing
@testable import AXe

@Suite("Broker endpoint wire")
struct HIDBrokerWireTests {
    private let udid = "00000000-0000-0000-0000-000000000001"

    @Test("The input lease and quarantine record keep the v3 endpoint path")
    func wireVersion() throws {
        let record = try HIDInputQuarantine.fileURL(simulatorUDID: udid).path
        #expect(record.hasSuffix("-v3.sock.quarantine.json"))
    }
}
