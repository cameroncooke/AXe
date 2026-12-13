import FBSimulatorControl
import Foundation

/// A raw snapshot of the display in use plus the point geometry AXe derives from it: the one built-in
/// primary display, or on a device with several built-in displays the active one.
///
/// The digitizer uses a device-portrait frame: the mode size, with its axes swapped when the
/// panel's native orientation is `rot90` or `rot270`. The interface rotation is
/// `(currentOrientation + nativeOrientation) mod 360`. This was verified on an iPhone (native `rot0`)
/// and, with physical rotation and orientation lock, on an iPad Pro (native `rot270`).
///
/// On the iPad a simulated rotation sometimes left `currentOrientation` at its previous value while the
/// interface turned. There, the reported device orientation followed the interface in every check,
/// including under orientation lock. When the two disagree, AXe refuses touches until a tree read
/// settles which is right (`settled(byApplicationFrames:)`). iPhones are exempt: an iPhone reports
/// `portraitUpsideDown` while its interface stays in landscape.
/// Equality compares the raw snapshot, not a settlement, so callers can detect display changes.
struct PhysicalDeviceDisplay: Codable, Sendable, Equatable {
    private let modeWidth: Double
    private let modeHeight: Double
    private let scale: Double
    private let nativeOrientation: String
    private let currentOrientation: String
    /// The reported non-flat device orientation, recorded only on panels whose native orientation is not `rot0`.
    private let sensorOrientation: String?
    private let orientation: FBSimulatorHIDDisplayRotation
    /// The display's ID, which the native display stream requests; nil when the reply omits it.
    let displayID: Int64?
    /// The digitizer `target`: the active display's ID on a device with several built-in displays (an
    /// iPhone Duo), and 0, the device's default display, on every other device.
    let hidTarget: UInt64
    /// The active display's `uniqueId` on a device with several built-in displays, which a screenshot
    /// request must name; nil on every other device, where the request names no display.
    let screenshotDisplayUniqueID: String?
    /// True when this is the active display of a device with several built-in displays and not its primary
    /// one: an iPhone Duo's inner screen, the only one that shows two apps side by side.
    let isSecondaryBuiltIn: Bool
    /// True on a device with several built-in displays, an iPhone Duo, whose screens turn from its pose
    /// (see `FBSimulatorDuoOrientation.quarterTurn`) and not from the device orientation every other device turns from.
    var turnsFromPose: Bool { screenshotDisplayUniqueID != nil }
    /// The interface orientation a tree read chose when the display and the device orientation disagreed.
    private var settledOrientation: FBSimulatorHIDDisplayRotation?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.modeWidth == rhs.modeWidth && lhs.modeHeight == rhs.modeHeight && lhs.scale == rhs.scale
            && lhs.nativeOrientation == rhs.nativeOrientation && lhs.currentOrientation == rhs.currentOrientation
            && lhs.sensorOrientation == rhs.sensorOrientation && lhs.orientation == rhs.orientation
            && lhs.displayID == rhs.displayID && lhs.hidTarget == rhs.hidTarget
            && lhs.screenshotDisplayUniqueID == rhs.screenshotDisplayUniqueID
            && lhs.isSecondaryBuiltIn == rhs.isSecondaryBuiltIn
    }

    var width: Double {
        get throws { try context.logicalSize.width }
    }

    var height: Double {
        get throws { try context.logicalSize.height }
    }

    /// The display as the digitizer takes it, as a simulator's is: the panel in its native
    /// orientation, turned by the interface.
    var context: FBSimulatorHIDDisplayContext {
        get throws {
            try FBSimulatorHIDDisplayContext(hidTarget: hidTarget,
                nativePixelSize: swapsAxes ? CGSize(width: modeHeight, height: modeWidth) : CGSize(width: modeWidth, height: modeHeight),
                scale: scale, rotation: resolvedOrientation())
        }
    }

    private var swapsAxes: Bool { nativeOrientation == "rot90" || nativeOrientation == "rot270" }
    private var portraitWidth: Double { (swapsAxes ? modeHeight : modeWidth) / scale }
    private var portraitHeight: Double { (swapsAxes ? modeWidth : modeHeight) / scale }

    init(response: [String: RemoteXPCValue]) throws {
        let output = response["CoreDevice.output"]?.dictionaryValue
        let displays = output?["displays"]?.arrayValue ?? []
        let builtIn = displays.compactMap(\.dictionaryValue).filter { $0["external"] == .bool(false) }
        let selected: [[String: RemoteXPCValue]]
        if builtIn.count > 1 {
            // An iPhone Duo. `primary` stays on the outer display whichever one is lit; `active` marks the
            // display in use. Neither or both are active while the device folds.
            selected = builtIn.filter { $0["active"] == .bool(true) }
            guard output?["current"] == .bool(true), selected.count == 1,
                  let id = selected[0]["displayId"]?.integer, id > 0,
                  let unique = selected[0]["uniqueId"]?.stringValue ?? selected[0]["uniqueId"]?.uuidValue?.uuidString,
                  !unique.isEmpty else {
                throw CLIOutputFailure(code: "screenChanged",
                    message: "The device did not report one active built-in display. It may be folding or "
                        + "unfolding. Try again.")
            }
            hidTarget = UInt64(id)
            screenshotDisplayUniqueID = unique
            isSecondaryBuiltIn = selected[0]["primary"] != .bool(true)
        } else {
            selected = builtIn.filter { $0["primary"] == .bool(true) }
            hidTarget = 0
            screenshotDisplayUniqueID = nil
            isSecondaryBuiltIn = false
        }
        guard output?["current"] == .bool(true),
              selected.count == 1, let display = selected.first,
              let native = display["nativeOrientation"]?.stringValue,
              let current = display["currentOrientation"]?.stringValue,
              let mode = display["currentMode"]?.dictionaryValue,
              let size = mode["size"]?.arrayValue, size.count == 2,
              let pixelWidth = size[0].number, let pixelHeight = size[1].number,
              let scale = mode["preferredUIScale"]?.number,
              pixelWidth.isFinite, pixelHeight.isFinite, scale.isFinite,
              pixelWidth > 0, pixelHeight > 0, scale > 0 else {
            throw DeviceServiceError.invalidProtocol("could not read the device display")
        }
        guard let nativeDegrees = Self.displayDegrees[native], let currentDegrees = Self.displayDegrees[current] else {
            throw DeviceServiceError.invalidProtocol("the primary device display reported an unknown orientation")
        }
        guard (pixelWidth / scale).isFinite, (pixelHeight / scale).isFinite else {
            throw DeviceServiceError.invalidProtocol("the primary device display reported an invalid scale")
        }
        displayID = display["displayId"]?.integer.flatMap { Int64(exactly: $0) }.flatMap { $0 > 0 ? $0 : nil }
        modeWidth = pixelWidth
        modeHeight = pixelHeight
        self.scale = scale
        nativeOrientation = native
        currentOrientation = current
        orientation = FBSimulatorHIDDisplayRotation(rawValue: (currentDegrees + nativeDegrees) % 360) ?? .rot0
        sensorOrientation = native == "rot0" ? nil
            : output?["orientation"]?.dictionaryValue?["currentDeviceNonFlatOrientation"]?.stringValue ?? Self.missingSensor
    }

    /// Clockwise degrees that turn a frame in the panel's native orientation, such as native H.264 video,
    /// upright for the current interface: the display's own rotation, or the settled interface's.
    var nativeFrameRotation: Int {
        guard let settledOrientation, let native = Self.displayDegrees[nativeOrientation] else {
            return Self.displayDegrees[currentOrientation] ?? 0
        }
        return (settledOrientation.rawValue - native + 360) % 360
    }

    /// True when the display and the device orientation disagree and no tree read has settled which is right.
    var needsSettling: Bool {
        guard settledOrientation == nil, let sensorOrientation, let reported = Self.deviceOrientation[sensorOrientation] else {
            return false
        }
        return reported != orientation
    }

    /// Settles a disagreement by the shape of the screen-sized application frames a tree read found. On
    /// 3 December 2026 an iPad on a keyboard case reported `landscapeLeft` and an app frame of 1389 × 970
    /// while its display still reported upside-down portrait; a screenshot confirmed `landscapeLeft`. The
    /// reported orientation wins when the frames have its shape and not the display's, and the display wins
    /// the other way round, which is what an app that does not support the device orientation would show.
    /// Frames that are not the size of the screen, such as windows, say nothing; two reports of the same
    /// shape, such as the two landscapes, cannot be told apart. Either way nothing is settled and the
    /// refusal stands.
    func settled(byApplicationFrames sizes: [CGSize]) -> PhysicalDeviceDisplay? {
        guard needsSettling, let sensorOrientation, let reported = Self.deviceOrientation[sensorOrientation] else {
            return nil
        }
        let screen = sizes.filter {
            (abs($0.width - portraitWidth) < 1 && abs($0.height - portraitHeight) < 1)
                || (abs($0.width - portraitHeight) < 1 && abs($0.height - portraitWidth) < 1)
        }
        guard let first = screen.first, abs(first.width - first.height) >= 1 else { return nil }
        let landscape = first.width > first.height
        guard screen.allSatisfy({ ($0.width > $0.height) == landscape }) else { return nil }
        var settled = self
        if Self.isLandscape(reported) == landscape, Self.isLandscape(orientation) != landscape {
            settled.settledOrientation = reported
        } else if Self.isLandscape(orientation) == landscape, Self.isLandscape(reported) != landscape {
            settled.settledOrientation = orientation
        } else {
            return nil
        }
        return settled
    }

    /// Points to pixels on this display.
    var uiScale: Double { scale }

    /// Clockwise degrees the interface is turned from the device's portrait.
    var interfaceDegrees: Int {
        get throws { try resolvedOrientation().rawValue }
    }

    /// The ID a live point lookup names: the display's own, or the digitizer target when the reply
    /// omits it.
    var lookupDisplayID: UInt32? {
        displayID.flatMap(UInt32.init(exactly:)) ?? (hidTarget > 0 ? UInt32(exactly: hidTarget) : nil)
    }

    /// Whether the display shows the interface orientation for a reported device orientation.
    func matches(deviceOrientation: String) -> Bool {
        Self.deviceOrientation[deviceOrientation] == orientation
    }

    /// Whether the interface has the orientation for a reported device orientation: as a tree read settled
    /// it, or as the display reports it when the two never disagreed.
    func interfaceMatches(deviceOrientation: String) -> Bool {
        (try? resolvedOrientation()) == Self.deviceOrientation[deviceOrientation]
    }

    /// True when the device reports this orientation and the display report shows another, with nothing
    /// yet settled: what an iPad's display report leaves when it stays a turn behind the interface.
    func lags(behind deviceOrientation: String) -> Bool {
        needsSettling && sensorOrientation == deviceOrientation
    }

    /// The display as an input session's observation. A device's caller reads its display before each
    /// operation, so the session's own checks find it unchanged (`FBSimulatorHIDFixedObservation`).
    var observation: FBSimulatorHIDSessionObservation {
        get throws {
            try FBSimulatorHIDSessionObservation(simulatorUDID: "physical-device", bootIdentity: "physical-device",
                screenID: UInt32(truncatingIfNeeded: hidTarget), screenUniqueID: screenshotDisplayUniqueID ?? "default",
                axDisplayID: lookupDisplayID ?? 0, displayContext: context, poseRevision: "operation-boundary")
        }
    }

    /// A point of the current interface as the digitizer's 0 to 1 coordinates of the panel. A device
    /// takes no point on the display's far edges.
    func normalized(_ point: CGPoint) throws -> CGPoint {
        let context = try context
        let size = context.logicalSize
        guard point.x < size.width, point.y < size.height, let unit = try? context.normalizedPoint(from: point) else {
            throw CLIOutputFailure(code: "pointOutsideDisplay",
                message: "Touch points must lie inside the \(size.width) × \(size.height) point device display.")
        }
        return unit
    }

    /// A point of the current interface in the display's own upright points, which a device hit test takes.
    func nativePoint(_ point: CGPoint) throws -> CGPoint {
        try context.nativePoint(fromLogical: point)
    }

    /// A frame in the display's own upright points, as SpringBoard reports its own elements, in the
    /// current interface's coordinates.
    func interfaceRect(fromNative rect: CGRect) throws -> CGRect {
        try context.logicalRect(fromNative: rect)
    }

    /// Refuses commands that need the interface orientation when the display state is not trustworthy.
    func requireResolvedOrientation() throws {
        _ = try resolvedOrientation()
    }

    private func resolvedOrientation() throws -> FBSimulatorHIDDisplayRotation {
        if let settledOrientation { return settledOrientation }
        if sensorOrientation == Self.missingSensor {
            throw CLIOutputFailure(code: "displayOrientationMismatch",
                message: "The device did not report its orientation, so AXe cannot confirm the display orientation. "
                    + "AXe sent no input. Read the screen again.")
        }
        if let sensorOrientation, let reported = Self.deviceOrientation[sensorOrientation], reported != orientation {
            throw CLIOutputFailure(code: "displayOrientationMismatch",
                message: "The device reports \(sensorOrientation), but its display reports a different orientation. "
                    + "This happens after some simulated rotations, or when the app does not support the device "
                    + "orientation, and a read of the screen did not show which is right. AXe sent no input. Rotate the "
                    + "device again, or to an orientation the app supports.")
        }
        return orientation
    }

    /// Recorded when the reply has no orientation field. A reported value such as `unknown` (flat since
    /// boot) is kept and accepted; only a missing field refuses, because the check cannot run at all.
    private static let missingSensor = "<missing>"
    private static func isLandscape(_ rotation: FBSimulatorHIDDisplayRotation) -> Bool {
        rotation == .rot90 || rotation == .rot270
    }
    private static let displayDegrees = ["rot0": 0, "rot90": 90, "rot180": 180, "rot270": 270]
    /// Device orientation names as CoreDevice reports them, mapped to the matching interface orientation.
    private static let deviceOrientation: [String: FBSimulatorHIDDisplayRotation] = [
        "portrait": .rot0, "landscapeRight": .rot90, "portraitUpsideDown": .rot180, "landscapeLeft": .rot270,
    ]
}
