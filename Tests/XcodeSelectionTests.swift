import Foundation
import Testing
@testable import AXe

// AXe never chooses an Xcode: it says that none is validly selected, and how to select one.
@Suite("Xcode selection")
struct XcodeSelectionTests {
    @Test("A selection is valid only when it is an Xcode that is still there")
    func valid() {
        #expect(XcodeSelection.isValid(selected: "/Applications/Xcode.app/Contents/Developer", exists: true))
        // Replaced by an update: the link still names it.
        #expect(!XcodeSelection.isValid(selected: "/Applications/Xcode-27.3.0-Beta.2.app/Contents/Developer", exists: false))
        #expect(!XcodeSelection.isValid(selected: "/Library/Developer/CommandLineTools", exists: true))
    }

    @Test("The error says to use xcode-select and names no Xcode to pick")
    func message() {
        #expect(XcodeSelection.message == "No valid Xcode is selected on this Mac. Select one with xcode-select in Terminal, "
            + "for example: sudo xcode-select -s /Applications/Xcode.app")
    }

    @Test("The status says so for AXe for Mac, and says nothing when all is well")
    func status() throws {
        let entry = RemoteServices.Entry("stopped")
        let fine = try RemoteServices.encoder.encode(RemoteServices.Status(server: entry, bridge: entry))
        #expect(!String(decoding: fine, as: UTF8.self).contains("xcodeSelected"))
        let wrong = try RemoteServices.encoder.encode(RemoteServices.Status(server: entry, bridge: entry, xcodeSelected: false))
        #expect(String(decoding: wrong, as: UTF8.self).contains(#""xcodeSelected":false"#))
    }
}
