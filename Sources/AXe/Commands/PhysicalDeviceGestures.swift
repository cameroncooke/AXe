import FBSimulatorControl
import Foundation

/// A simulator's gestures on a physical device: the same paths, pinches and two-finger gestures, laid
/// out on the device's display.
enum PhysicalDeviceGestures {
    /// `expecting` is the display a path's points were worked out on: a path laid out inside an element is
    /// refused when the display is no longer that one, as a tap by ID is.
    static func path(
        _ request: SelectedHIDPath,
        edge: FBSimulatorHIDLogicalEdge? = nil,
        on input: PhysicalDeviceInput,
        expecting measured: PhysicalDeviceDisplay? = nil
    ) async throws {
        try request.validate()
        try await wait(request.preDelay)
        let display = try await input.display()
        if let measured, measured != display {
            throw CLIOutputFailure(code: "screenChanged",
                message: "The device display changed after the element was read, so nothing was sent. Read the screen again.")
        }
        // The client sleeps both outer delays: a post-delay inside the broker operation would make an
        // interrupt after the lift report an unknown outcome.
        var path = request
        path.preDelay = 0
        path.postDelay = 0
        let primitives = try path.primitives(logicalSize: CGSize(width: display.width, height: display.height))
        try await input.send(.composite(primitives.map(\.event)), on: display, edge: edge)
        try await wait(request.postDelay)
    }

    static func pinch(_ request: SelectedHIDPinch, on input: PhysicalDeviceInput) async throws {
        try request.validate()
        let display = try await input.display()
        try await input.gesture(request.event(observation: display.observation), on: display)
    }

    static func complete(_ request: SelectedHIDCompleteGesture, on input: PhysicalDeviceInput) async throws {
        let display = try await input.display()
        try await input.gesture(request.event(observation: display.observation), on: display)
    }

    private static func wait(_ seconds: TimeInterval) async throws {
        if seconds > 0 { try await Task.sleep(for: .seconds(seconds)) }
    }
}
