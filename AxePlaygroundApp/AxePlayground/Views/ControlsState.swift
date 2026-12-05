import Foundation
import CoreGraphics

struct ControlsState: Encodable {
    let fixtureVersion = 6
    let traceScope = "controls-page"
    let generation: UUID
    let pid: Int32
    let sequence: Int
    let event: String
    let counts: [String: Int]
    let advancedSliders: [String: Float]
    let waitTargetVisible: Bool
    let waitDuplicateVisible: Bool
    let targetAppearedUptime: TimeInterval
    let scheduleGeneration: Int
    let slider: Float
    let switchOn: Bool
    let text: String
    let textFocused: Bool
    let keyboardVisible: Bool
    let listOffsetY: Double
    let pageOffsetY: Double
    let canvasOffsetX: Double
    let canvasOffsetY: Double
    let pinchScale: Double
    let rotationRadians: Double
    let panX: Double
    let panY: Double
    let touchX: Double
    let touchY: Double
    let width: Double
    let height: Double
    let interfaceOrientation: Int
    let windowTraceLimit = 4096
    let windowTraceDropped: Int
    let activeWindowTouches: Int
    let windowFirstX: Double
    let windowFirstY: Double
    let windowLastX: Double
    let windowLastY: Double
    let windowTouchTrace: [ControlsContact]
    let recognizerTraceDropped: Int
    let recognizerTrace: [ControlsRecognizerEvent]
    let frames: [ControlsFrame]
    let geometry: [String: ControlsRect]
    /// `geometry` in the screen's coordinates: in split view the window does not start at the screen's origin.
    let screenGeometry: [String: ControlsRect]
}

struct ControlsContact: Codable {
    let contactID: Int
    let phase: String
    /// The point in the window's coordinates.
    let x: Double
    let y: Double
    /// The same point in the screen's coordinates.
    let screenX: Double
    let screenY: Double
    let timestamp: TimeInterval
    let activeTouches: Int
    let hitView: String
}

struct ControlsRecognizerEvent: Codable {
    let name: String
    let state: Int
    let touches: Int
    let timestamp: TimeInterval
    let x: Double
    let y: Double
}

struct ControlsFrame: Codable {
    let className: String
    let id: String
    let frame: String
    let bounds: String
    let hidden: Bool
    let alpha: Double
    let inWindow: Bool
    let subviewCount: Int
    let ambiguous: Bool

    enum CodingKeys: String, CodingKey {
        case className = "class"
        case id, frame, bounds, hidden, alpha, inWindow, subviewCount, ambiguous
    }
}

struct ControlsRect: Codable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: CGRect) {
        x = Double(rect.minX)
        y = Double(rect.minY)
        width = Double(rect.width)
        height = Double(rect.height)
    }
}
