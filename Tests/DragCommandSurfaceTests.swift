import Testing
import Foundation
import FBSimulatorControl
@testable import AXe

@Suite("Drag Command Surface Tests")
struct DragCommandSurfaceTests {
    @Test("Drag help includes coordinate and timing options")
    func dragHelpIncludesCoordinateAndTimingOptions() async throws {
        let result = try await TestHelpers.runAxeCommand("drag --help")

        #expect(result.output.contains("--start-x"))
        #expect(result.output.contains("--start-y"))
        #expect(result.output.contains("--end-x"))
        #expect(result.output.contains("--end-y"))
        #expect(result.output.contains("--duration"))
        #expect(result.output.contains("--steps"))
    }

    @Test("Invalid drag coordinates fail validation")
    func invalidDragCoordinatesFailValidation() async throws {
        let result = try await TestHelpers.runAxeCommandAllowFailure(
            "drag --start-x 100 --start-y 100 --end-x 100 --end-y 100 --udid invalid"
        )

        #expect(result.exitCode != 0)
        #expect(result.output.contains("Start and end points must be different."))
    }

    @Test("Too many drag steps fails validation")
    func tooManyDragStepsFailsValidation() async throws {
        let result = try await TestHelpers.runAxeCommandAllowFailure(
            "drag --start-x 100 --start-y 100 --end-x 100 --end-y 200 --steps 1001 --udid invalid"
        )

        #expect(result.exitCode != 0)
        #expect(result.output.contains("Steps must be between 1 and 1000."))
    }
}
