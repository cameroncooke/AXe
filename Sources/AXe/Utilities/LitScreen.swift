@preconcurrency import FBControlCore
import FBSimulatorControl
import Foundation
import IOSurface

/// The screen of the simulator that is lit now, as its display report gives it.
///
/// An iPhone Duo has two screens and lights one at a time: the outer screen while it is closed,
/// the inner one while it is open. Measured on an iOS 27.2 Duo simulator (20 November 2026):
/// the framebuffer `FBFramebuffer.mainScreenSurface` gives is always the inner screen, and goes
/// still while the Duo is closed, so the host takes each screen's own surface
/// (`FBFramebuffer.builtInDisplaySurfaces`) and streams the lit one. The default touch connection
/// sends to the outer screen whichever is lit, so touches go on a connection aimed at the lit
/// screen (`FBSimulatorHID.ready(for:displayContext:)`), in its upright points.
struct MirrorLitScreen: Equatable, Sendable {
    var displayID: UInt32
    var uniqueID: UUID
    var nativeWidth: Double         // pixels, in the panel's own unturned shape
    var nativeHeight: Double
    var scale: Int
    var rotation: Int               // degrees, as the display reports it
    var role: String                // main, outer or inner

    var quarterTurned: Bool { rotation == 90 || rotation == 270 }

    /// The screen's upright size in points.
    var logicalWidth: Double { (quarterTurned ? nativeHeight : nativeWidth) / Double(max(scale, 1)) }
    var logicalHeight: Double { (quarterTurned ? nativeWidth : nativeHeight) / Double(max(scale, 1)) }

    /// What `pick` needs of one row of a display report.
    struct Row: Equatable, Sendable {
        var displayID: UInt32
        var uniqueID: UUID
        var integrated: Bool
        var active: Bool?
        var rotation: Int?          // nil for a rotation this code does not know
        var nativeWidth: Double
        var nativeHeight: Double
        var scale: Int

        init(displayID: UInt32, uniqueID: UUID, integrated: Bool, active: Bool?, rotation: Int?, nativeWidth: Double, nativeHeight: Double, scale: Int) {
            self.displayID = displayID; self.uniqueID = uniqueID; self.integrated = integrated; self.active = active
            self.rotation = rotation; self.nativeWidth = nativeWidth; self.nativeHeight = nativeHeight; self.scale = scale
        }

        init(_ row: FBSimulatorDisplayInfoRow) {
            let rotation: Int?
            switch row.currentOrientation {
            case .rot0: rotation = 0
            case .rot90: rotation = 90
            case .rot180: rotation = 180
            case .rot270: rotation = 270
            @unknown default: rotation = nil
            }
            self.init(displayID: row.displayID, uniqueID: row.uniqueID, integrated: row.integrated, active: row.active,
                      rotation: rotation, nativeWidth: row.nativeWidth, nativeHeight: row.nativeHeight, scale: row.pointScale)
        }
    }

    /// The lit screen among a display report's rows: the built-in screen marked active, or the only
    /// built-in screen. With two, the smaller is the outer one. Nil when none can be told.
    ///
    /// With two screens and the hinge's angle in `hinge`, a Duo open flat has its inner screen lit
    /// whatever the report marks active. The report can be wrong for a long time: a Duo open at 180
    /// degrees, its inner screen showing the home screen, had its outer screen marked active, and
    /// most reads of it timed out or found the screens still changing, while its hinge read
    /// correctly at once (iOS 27.2, 20 November 2026).
    ///
    /// A closed Duo is another matter: there the report is believed when it marks a screen active.
    /// iOS can leave the inner screen lit with the hinge shut, after the Duo has stood half open for
    /// a second or more, and then the outer screen really is dark: a capture of the inner screen
    /// showed the home screen, and the report said so, with the hinge at 0 (iOS 27.3, 21 November
    /// 2026). Only when the report marks neither is the closed Duo's outer screen taken as lit.
    /// In between, where iOS chooses the screen by the angle and the way the Duo is held, the report
    /// decides.
    static func pick(from rows: [Row], hinge: Double? = nil) -> MirrorLitScreen? {
        let screens = rows.filter { $0.integrated && $0.nativeWidth > 0 && $0.nativeHeight > 0 }
        var lit = screens.count == 1 ? screens.first : screens.first { $0.active == true }
        if screens.count == 2, let hinge {
            let bySize = screens.sorted { $0.nativeWidth * $0.nativeHeight < $1.nativeWidth * $1.nativeHeight }
            if hinge >= openFlat { lit = bySize[1] } else if hinge <= shut, lit == nil { lit = bySize[0] }
        }
        guard let lit, let rotation = lit.rotation else { return nil }
        let role: String
        if screens.count == 2, let other = screens.first(where: { $0.displayID != lit.displayID }) {
            role = lit.nativeWidth * lit.nativeHeight <= other.nativeWidth * other.nativeHeight ? "outer" : "inner"
        } else {
            role = "main"
        }
        return MirrorLitScreen(displayID: lit.displayID, uniqueID: lit.uniqueID, nativeWidth: lit.nativeWidth,
                               nativeHeight: lit.nativeHeight, scale: lit.scale, rotation: rotation, role: role)
    }

    /// At or past this hinge angle a Duo is open flat; at or below `shut` it is closed.
    static let openFlat = 175.0
    static let shut = 5.0

    static func read(for simulator: FBSimulator) async -> MirrorLitScreen? {
        await readAnswer(for: simulator).screen
    }

    /// The lit screen, and whether the simulator answered the read at all: a read that fails, as on
    /// a simulator that has stopped answering, is told apart from one that found no lit screen. On a
    /// simulator with two screens the hinge is read too, about 3 ms, for `pick`, and given back: it
    /// is read even when the display report could not be, as the hinge answers when that does not.
    /// `hinged` says whether the simulator has two screens, when the caller knows.
    static func readAnswer(for simulator: FBSimulator, hinged: Bool? = nil) async -> (answered: Bool, screen: MirrorLitScreen?, hinge: Double?) {
        let info = try? await FBSimulatorDisplayInfoReader.read(for: simulator)
        let rows = info?.rows.map(Row.init) ?? []
        let two = hinged ?? (rows.filter(\.integrated).count == 2)
        let hinge = two ? (try? await FBSimulatorHingeReader.read(for: simulator))?.sensedDegrees : nil
        guard info != nil else { return (false, nil, hinge) }
        return (true, pick(from: rows, hinge: hinge), hinge)
    }

    /// The geometry a touch connection aimed at this screen needs.
    func context() throws -> FBSimulatorHIDDisplayContext {
        guard let turn = FBSimulatorHIDDisplayRotation(rawValue: rotation) else {
            throw CLIError(errorDescription: "The simulator's screen reported an unsupported rotation.", code: .captureFailed)
        }
        return try FBSimulatorHIDDisplayContext(hidTarget: UInt64(displayID),
            nativePixelSize: CGSize(width: nativeWidth, height: nativeHeight), scale: Double(scale), rotation: turn)
    }

    /// Whether `surface` is this screen's, by its size: the Duo's two screens differ in size.
    func owns(_ surface: IOSurface) -> Bool {
        let width = Double(IOSurfaceGetWidth(surface)), height = Double(IOSurfaceGetHeight(surface))
        return (abs(width - nativeWidth) < 2 && abs(height - nativeHeight) < 2) || (abs(width - nativeHeight) < 2 && abs(height - nativeWidth) < 2)
    }
}
