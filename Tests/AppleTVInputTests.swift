import FBControlCore
import FBSimulatorControl
import Testing
@testable import AXe

struct AppleTVInputTests {
    @Test func plainRemoteInputNeedsNoDigitizer() throws {
        let right = FBSimulatorHIDEvent.shortKeyPress(79)
        let key = try OrdinaryBrokerKeyboard(right)
        let home = SelectedButtonRequest(kind: .home, duration: nil, expectedBoot: nil)
        #expect(try OrdinaryBrokerInput.appleTVEvent(for: .ordinaryKeyboard(key), family: .familyAppleTV) == right)
        #expect(try OrdinaryBrokerInput.appleTVEvent(for: .button(home), family: .familyAppleTV) == .shortButtonPress(.homeButton))
        #expect(try OrdinaryBrokerInput.appleTVEvent(for: .ordinaryKeyboard(key), family: .familyiPhone) == nil)
    }

    @Test func displayBoundInputStillRequiresAdmission() throws {
        let button = SelectedButtonRequest(kind: .home, duration: nil, expectedBoot: "boot")
        let tap = OrdinaryBrokerInput.touchPrimitives(x: 1, y: 2, hold: nil)
        #expect(try OrdinaryBrokerInput.appleTVEvent(for: .button(button), family: .familyAppleTV) == nil)
        #expect(try OrdinaryBrokerInput.appleTVEvent(for: .contact(tap), family: .familyAppleTV) == nil)
    }
}
