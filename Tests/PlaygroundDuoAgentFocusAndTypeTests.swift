import Foundation
import Testing

// Kept in its own file: swift test --filter PlaygroundAgentFocusAndTypeTests selects every
// suite in the matching file, and this suite is skipped without a Duo simulator.
// Only the inner landscape screen: at outer0 the check is the iPhone suite's, on a phone-sized
// portrait screen 1.
@Suite("Playground Duo Agent Focus And Type E2E", .serialized, .enabled(if: isDuoPlaygroundE2EEnabled))
struct PlaygroundDuoAgentFocusAndTypeTests {
    @Test("Find, focus and type on the inner landscape screen", arguments: PlaygroundFocusField.allCases)
    private func innerLandscape(_ field: PlaygroundFocusField) async throws {
        try await PlaygroundFocusTypeCheck.run(field: field, position: .inner90)
    }
}
