import AppKit
import RemoteCore
import SwiftUI

// The pictures in the welcome window. Three are drawn on a map, with this Mac at home on it, and each plays a
// short story on a loop: Xcode building an app and putting it on an iPhone that has left home, a simulator
// streamed to an iPhone and an iPhone Duo and scrolled from there, a simulator on another Mac in a window here.
// The fourth is the menu bar, with the menu opening.
// Each is drawn in a space 720 wide and 240 high, the width of the window.
// With Reduce Motion on, each holds still on the frame that says the most.

enum WelcomePicture {
    static let size = CGSize(width: 720, height: 240)
}

// MARK: Time

/// 0 before `start`, 1 after `end`, eased between.
private func ramp(_ time: Double, _ start: Double, _ end: Double) -> Double {
    guard end > start else { return time >= end ? 1 : 0 }
    let x = min(max((time - start) / (end - start), 0), 1)
    return x * x * (3 - 2 * x)
}

/// Runs `content` with a clock that goes round every `period` seconds, or holds at `still`.
private struct Loop<Content: View>: View {
    let period: Double
    let still: Double
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var began = Date()

    var body: some View {
        if let held = TestHooks.pictureTime {
            content(held)
        } else if reduceMotion {
            content(still)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30)) { clock in
                content(clock.date.timeIntervalSince(began).truncatingRemainder(dividingBy: period))
            }
        }
    }
}

// MARK: Colours

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

private let navy = Color(hex: 0x141B4D)
private let night = Color(hex: 0x0E0F2A)
private let green = Color(hex: 0x30D158)
private let orange = Color(hex: 0xFF9A5C)
private let pink = Color(hex: 0xFF5F8F)
/// The rows of the app on the simulator. Each has its own colour, so how far the list has scrolled can be read
/// from across the picture, and seen to be the same on every screen.
private let rows: [Color] = [0xFF8A5B, 0xFFC94D, 0x3CCB9B, 0x5AA9FF, 0xA77BF3, 0xFF6F91, 0x48C6D9].map { Color(hex: $0) }

/// The map's colours, by day and by night.
private struct Ground {
    let land, water, park, road, casing, route, ink, halo, edge, stand, shadow: Color

    static func of(_ scheme: ColorScheme) -> Ground {
        scheme == .dark
            ? Ground(land: Color(hex: 0x1C2230), water: Color(hex: 0x16314F), park: Color(hex: 0x1D3A2E), road: Color(hex: 0x2E3648),
                     casing: Color(hex: 0x1C2230), route: Color(hex: 0x4C8DFF), ink: Color(hex: 0xE6ECF7), halo: Color(hex: 0x1C2230),
                     edge: Color(hex: 0xE9EDF5), stand: Color(hex: 0xB4BCD2), shadow: .black.opacity(0.4))
            : Ground(land: Color(hex: 0xEAF0F6), water: Color(hex: 0xC3E0FB), park: Color(hex: 0xCFEACF), road: .white,
                     casing: .white, route: Color(hex: 0x2F7BF6), ink: Color(hex: 0x1D3557), halo: .white,
                     edge: .white, stand: navy, shadow: Color(hex: 0x1B2440).opacity(0.16))
    }

    /// A line through `numbers`: where it starts, then two control points and an end for each curve.
    static func curve(_ numbers: [CGFloat], closingThrough corners: [CGPoint]? = nil) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: numbers[0], y: numbers[1]))
        for start in stride(from: 2, to: numbers.count - 5, by: 6) {
            path.addCurve(to: CGPoint(x: numbers[start + 4], y: numbers[start + 5]),
                          control1: CGPoint(x: numbers[start], y: numbers[start + 1]),
                          control2: CGPoint(x: numbers[start + 2], y: numbers[start + 3]))
        }
        if let corners {
            for corner in corners { path.addLine(to: corner) }
            path.closeSubpath()
        }
        return path
    }

    static let waters = [
        curve([498, 0, 520, 44, 610, 62, 720, 40], closingThrough: [CGPoint(x: 720, y: 0)]),
        curve([0, 178, 60, 168, 120, 196, 150, 240], closingThrough: [CGPoint(x: 0, y: 240)]),
    ]
    static let parks = [
        curve([286, 0, 292, 38, 362, 58, 432, 44, 470, 36, 482, 12, 478, 0], closingThrough: []),
        curve([398, 240, 396, 196, 452, 172, 512, 184, 560, 194, 580, 220, 578, 240], closingThrough: []),
        curve([96, 0, 100, 26, 70, 50, 0, 48], closingThrough: [CGPoint(x: 0, y: 0)]),
    ]
    static let roads: [(Path, CGFloat)] = [
        (curve([0, 74, 150, 92, 250, 22, 400, 60, 550, 98, 600, 132, 720, 96]), 11),
        (curve([214, 240, 226, 160, 300, 140, 322, 0]), 11),
        (curve([0, 138, 90, 150, 150, 210, 300, 214, 450, 218, 560, 150, 720, 190]), 7),
        (curve([462, 0, 470, 70, 520, 110, 640, 240]), 7),
        (curve([60, 0, 80, 80, 40, 160, 70, 240]), 5),
        (curve([560, 0, 590, 70, 680, 80, 720, 70]), 5),
    ]
}

// MARK: The story a streamed simulator tells

/// What happens to the simulator in the two pictures that stream one: the list is dragged up, a row is touched
/// and opens, and it all goes back for the next time round.
private struct StreamStory {
    static let period = 10.0
    /// Part way through the first drag: the finger is down and the list has moved on every screen.
    static let still = 1.7
    /// The row that gets touched, once the list has been dragged up.
    static let touchedRow = 4

    /// How far the list has scrolled, from 0 to 1.
    let scroll: Double
    /// A finger on the screen, from 0 (lifted) to 1 (down), and how far down the screen it is.
    let finger: Double
    let fingerY: Double
    /// The ring a touch leaves, spreading from 0 to 1.
    let ripple: Double
    /// The row as the app shows it pressed, and the screen it opens sliding in, each from 0 to 1.
    let pressed: Double
    let opened: Double

    init(time: Double) {
        let up = ramp(time, 0.9, 2.2)
        let down = ramp(time, 8.3, 9.4)
        scroll = up * (1 - down)
        let dragUp = ramp(time, 0.6, 0.8) * (1 - ramp(time, 2.3, 2.5))
        let tap = ramp(time, 3.3, 3.42) * (1 - ramp(time, 3.75, 3.9))
        let dragDown = ramp(time, 8.05, 8.2) * (1 - ramp(time, 9.5, 9.7))
        finger = max(dragUp, tap, dragDown)
        fingerY = 0.73 - 0.46 * up + 0.27 * ramp(time, 2.7, 3.2) - 0.27 * ramp(time, 7.6, 8.0) + 0.46 * down
        ripple = ramp(time, 3.35, 3.95)
        pressed = ramp(time, 3.5, 3.62) * (1 - ramp(time, 4.0, 4.2))
        opened = ramp(time, 4.05, 4.55) * (1 - ramp(time, 7.5, 8.0))
    }
}

// MARK: Drawing

private extension GraphicsContext {
    func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat, _ color: Color) {
        guard width > 0, height > 0 else { return }
        fill(Path(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: radius), with: .color(color))
    }

    func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: Color) {
        fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)), with: .color(color))
    }

    func symbol(_ name: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat, _ color: Color) {
        draw(Text(Image(systemName: name)).font(.system(size: size, weight: .bold)).foregroundStyle(color), at: CGPoint(x: x, y: y))
    }

    /// A place name, as a map writes one: with a rim, so it reads over roads and water.
    func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ ground: Ground) {
        let words = Text(text).font(.system(size: 12, weight: .bold))
        let rim = resolve(words.foregroundStyle(ground.halo))
        for step in 0..<12 {
            let angle = Double(step) * .pi / 6
            draw(rim, at: CGPoint(x: x + 1.8 * cos(angle), y: y + 1.8 * sin(angle)))
        }
        draw(resolve(words.foregroundStyle(ground.ink)), at: CGPoint(x: x, y: y))
    }

    func map(_ ground: Ground) {
        fill(Path(CGRect(origin: .zero, size: WelcomePicture.size)), with: .color(ground.land))
        for water in Ground.waters { fill(water, with: .color(ground.water)) }
        for park in Ground.parks { fill(park, with: .color(ground.park)) }
        for (road, width) in Ground.roads {
            stroke(road, with: .color(ground.road), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
    }

    /// The way from one device to another, with `beads` running along it from its start.
    func route(_ path: Path, _ ground: Ground, time: Double? = nil, beads: Int = 2) {
        stroke(path, with: .color(ground.casing), style: StrokeStyle(lineWidth: 12, lineCap: .round))
        stroke(path, with: .color(ground.route), style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
        guard let time else { return }
        for bead in 0..<beads {
            let along = (time / 1.8 + Double(bead) / Double(beads)).truncatingRemainder(dividingBy: 1)
            if let point = path.trimmedPath(from: 0, to: max(along, 0.001)).currentPoint {
                dot(point.x, point.y, 2.6, .white)
            }
        }
    }

    /// A round mark on a device's corner, saying where it is.
    func badge(_ name: String, _ x: CGFloat, _ y: CGFloat, _ color: Color, _ ground: Ground) {
        dot(x, y, 15.25, ground.edge)
        dot(x, y, 12.75, color)
        symbol(name, x, y, size: 11, .white)
    }

    /// A Mac whose body starts at `x`. `screen` draws on its display, and is clipped to it.
    func mac(x: CGFloat, _ ground: Ground, screen: (inout GraphicsContext, CGRect) -> Void) {
        fill(Path(ellipseIn: CGRect(x: x + 22, y: 171.5, width: 96, height: 9)), with: .color(ground.shadow))
        box(x - 3, 59, 146, 98, 13, ground.edge)
        box(x + 61, 150, 18, 20, 0, ground.edge)
        box(x + 39, 163, 62, 12, 6, ground.edge)
        box(x, 62, 140, 92, 10, navy)
        box(x + 65, 154, 10, 12, 0, ground.stand)
        box(x + 42, 166, 56, 6, 3, ground.stand)
        let display = CGRect(x: x + 5, y: 67, width: 130, height: 82)
        var layer = self
        layer.clip(to: Path(roundedRect: display, cornerRadius: 5.5))
        screen(&layer, display)
    }

    /// An iPhone, or anything else with a screen inside a dark rim. `screen` draws on the screen, clipped to it.
    func device(_ body: CGRect, radius: CGFloat, rim: CGFloat = 4, _ ground: Ground, screen: (inout GraphicsContext, CGRect) -> Void) {
        fill(Path(ellipseIn: CGRect(x: body.midX - body.width * 0.42, y: body.maxY + 2.5, width: body.width * 0.84, height: 8)), with: .color(ground.shadow))
        fill(Path(roundedRect: body.insetBy(dx: -3, dy: -3), cornerRadius: radius + 3, style: .continuous), with: .color(ground.edge))
        fill(Path(roundedRect: body, cornerRadius: radius, style: .continuous), with: .color(night))
        let display = body.insetBy(dx: rim, dy: rim)
        var layer = self
        layer.clip(to: Path(roundedRect: display, cornerRadius: radius - rim + 0.5, style: .continuous))
        screen(&layer, display)
    }

    /// The app on the simulator: a list of rows that scrolls, one of which can be touched, and the screen that
    /// row opens. It is drawn in proportion to `frame`, so every copy shows the same thing at the same moment.
    func feed(_ frame: CGRect, radius: CGFloat, _ story: StreamStory) {
        var layer = self
        layer.clip(to: Path(roundedRect: frame, cornerRadius: radius, style: .continuous))
        layer.translateBy(x: frame.minX, y: frame.minY)
        let width = frame.width, height = frame.height
        let header = height * 0.15, row = height * 0.2, gap = height * 0.045, margin = width * 0.1
        let travel = 3 * (row + gap)
        func top(_ layer: GraphicsContext) {
            layer.box(0, 0, width, header, 0, Color(hex: 0xF4F5F9))
            layer.box(width * 0.34, header * 0.42, width * 0.32, header * 0.26, header * 0.13, night)
        }
        layer.box(0, 0, width, height, 0, .white)
        for (index, color) in rows.enumerated() {
            let y = header + gap + Double(index) * (row + gap) - travel * story.scroll
            layer.box(margin, y, width - 2 * margin, row, row * 0.28, color)
            if index == StreamStory.touchedRow, story.pressed > 0 {
                layer.box(margin, y, width - 2 * margin, row, row * 0.28, .black.opacity(0.22 * story.pressed))
            }
            layer.dot(margin + row * 0.5, y + row * 0.5, row * 0.27, .white.opacity(0.92))
            layer.box(margin + row, y + row * 0.28, (width - 2 * margin - row) * 0.72, row * 0.15, row * 0.075, .white.opacity(0.92))
            layer.box(margin + row, y + row * 0.56, (width - 2 * margin - row) * 0.46, row * 0.15, row * 0.075, .white.opacity(0.6))
        }
        top(layer)
        // The screen the touched row opens, pushed in from the right.
        if story.opened > 0 {
            var detail = layer
            detail.translateBy(x: width * (1 - story.opened), y: 0)
            detail.box(0, 0, width, height, 0, .white)
            detail.box(margin, header + gap, width - 2 * margin, height * 0.36, row * 0.28, rows[StreamStory.touchedRow])
            detail.dot(width * 0.5, header + gap + height * 0.18, height * 0.085, .white.opacity(0.92))
            detail.box(margin, header + gap + height * 0.42, (width - 2 * margin) * 0.8, row * 0.17, row * 0.085, Color(hex: 0xC9D1E0))
            detail.box(margin, header + gap + height * 0.5, (width - 2 * margin) * 0.55, row * 0.17, row * 0.085, Color(hex: 0xDDE3EE))
            detail.box(margin, header + gap + height * 0.58, (width - 2 * margin) * 0.68, row * 0.17, row * 0.085, Color(hex: 0xDDE3EE))
            top(detail)
        }
    }

    /// A fingertip on a screen, and the ring a tap leaves.
    func touch(_ x: CGFloat, _ y: CGFloat, radius: CGFloat, _ amount: Double, ripple: Double = 0) {
        if amount > 0 {
            dot(x, y, radius * 1.9, .black.opacity(0.16 * amount))
            dot(x, y, radius, .black.opacity(0.5 * amount))
        }
        if ripple > 0, ripple < 1 {
            let spread = radius * (1.6 + 2.2 * ripple)
            stroke(Path(ellipseIn: CGRect(x: x - spread, y: y - spread, width: 2 * spread, height: 2 * spread)),
                   with: .color(.black.opacity(0.5 * (1 - ripple))), lineWidth: max(1, radius * 0.4))
        }
    }

    /// The Mac a simulator runs on: its desktop, and the Simulator window with the app in it.
    /// `late` is the story a moment ago, which is when a touch from another device lands here.
    func simulatorMac(x: CGFloat, _ ground: Ground, _ story: StreamStory, late: StreamStory) {
        mac(x: x, ground) { screen, display in
            screen.fill(Path(display), with: .linearGradient(Gradient(colors: [Color(hex: 0x3B6BE8), Color(hex: 0x9B5DE8)]),
                                                             startPoint: display.origin, endPoint: CGPoint(x: display.maxX, y: display.maxY)))
            screen.box(display.minX, display.minY, display.width, 5, 0, .white.opacity(0.24))
            // The Dock.
            screen.box(x + 38, 141, 64, 8, 3, .white.opacity(0.28))
            for (index, color) in [orange, green, Color(hex: 0x4C8DFF), Color(hex: 0xFFD60A), pink, Color(hex: 0xB281EB)].enumerated() {
                screen.box(x + 42 + CGFloat(index) * 9.6, 142.5, 5, 5, 1.5, color)
            }
            // The Simulator: its little title bar, and the iPhone under it.
            screen.box(x + 51, 73, 38, 7, 2.5, Color(hex: 0xF1F2F6))
            for (index, color) in [Color(hex: 0xFF5F57), Color(hex: 0xFEBC2E), Color(hex: 0x28C840)].enumerated() {
                screen.dot(x + 55.5 + CGFloat(index) * 4.5, 76.5, 1.4, color)
            }
            screen.box(x + 72, 75.3, 13, 2.4, 1.2, Color(hex: 0xB9C0D4))
            screen.box(x + 53, 81.5, 34, 57, 8, Color(hex: 0x0B0B10))
            let app = CGRect(x: x + 55, y: 83.5, width: 30, height: 53)
            screen.feed(app, radius: 6, story)
            screen.touch(app.midX, app.minY + app.height * late.fingerY, radius: 2.6, late.finger, ripple: late.ripple)
        }
    }
}

// MARK: Wireless Bridge

private enum XcodeIcon {
    /// Xcode's own icon, from a released copy on this Mac: a beta has a different icon, which is not the one
    /// people know. It is asked for large, so the artwork drawn is the sharp one and not the 32 point one scaled up.
    @MainActor static let image: NSImage? = {
        let released = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "com.apple.dt.Xcode").first { copy in
            let icon = Bundle(url: copy)?.object(forInfoDictionaryKey: "CFBundleIconName") as? String ?? ""
            return !icon.localizedCaseInsensitiveContains("beta")
        }
        guard let released else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: released.path)
        icon.size = NSSize(width: 256, height: 256)
        return icon
    }()
}

/// Wireless Bridge: the Mac is at home, inside its Wi‑Fi; the iPhone is across the map on mobile data. Xcode
/// builds an app, the app travels out to the iPhone and installs there, and then it opens.
struct BridgeIllustration: View {
    private static let route = Ground.curve([224, 112, 300, 112, 290, 196, 380, 190, 470, 184, 500, 70, 566, 104])
    private static let phone = CGRect(x: 570, y: 44, width: 64, height: 128)
    /// The place on the iPhone's home screen the app lands in.
    private static let slot = CGRect(x: 596, y: 104, width: 12, height: 12)

    var body: some View {
        let xcode = XcodeIcon.image
        Loop(period: 8, still: 6.8) { time in
            Canvas { context, _ in
                Self.draw(&context, time: time, xcode: xcode)
            }
            .frame(width: WelcomePicture.size.width, height: WelcomePicture.size.height)
        }
        .accessibilityElement()
        .accessibilityLabel("Xcode on a Mac at home builds an app, installs it on an iPhone that is away on mobile data, and opens it there.")
    }

    private static func appIcon(_ context: GraphicsContext, _ frame: CGRect, radius: CGFloat) {
        context.fill(Path(roundedRect: frame, cornerRadius: radius, style: .continuous),
                     with: .linearGradient(Gradient(colors: [orange, pink]), startPoint: frame.origin, endPoint: CGPoint(x: frame.maxX, y: frame.maxY)))
        context.dot(frame.midX, frame.midY, frame.width * 0.22, .white.opacity(0.95))
    }

    private static func draw(_ context: inout GraphicsContext, time: Double, xcode: NSImage?) {
        let ground = Ground.of(context.environment.colorScheme)
        // Everything is put back just before the loop comes round.
        let kept = 1 - ramp(time, 7.5, 7.85)
        let built = ramp(time, 0.4, 1.9) * kept
        let succeeded = ramp(time, 1.95, 2.15) * kept
        let sent = ramp(time, 2.3, 4.2)
        let parcel = ramp(time, 2.1, 2.3) * (1 - ramp(time, 4.1, 4.3))
        let landed = ramp(time, 4.15, 4.3) * kept
        let installed = ramp(time, 4.3, 5.3)
        let installing = ramp(time, 4.2, 4.3) * (1 - ramp(time, 5.3, 5.45))
        let opened = ramp(time, 5.6, 6.1)

        context.map(ground)
        // Home Wi‑Fi, as far as it reaches.
        let reach = Path(ellipseIn: CGRect(x: 46, y: 12, width: 208, height: 208))
        context.fill(reach, with: .color(ground.route.opacity(0.12)))
        context.stroke(reach, with: .color(ground.route.opacity(0.4)), lineWidth: 1.5)
        context.route(route, ground)
        // Half way there, and still connected. The tick swells as the app goes by.
        let passing = ramp(time, 3.0, 3.2) * (1 - ramp(time, 3.25, 3.6))
        context.dot(380, 190, 12.25 * (1 + 0.2 * passing), ground.route)
        context.dot(380, 190, 9.75 * (1 + 0.2 * passing), ground.edge)
        context.symbol("checkmark", 380, 190, size: 9, ground.route)

        // The Mac: Xcode, the build's progress, and the three things it does.
        context.mac(x: 80, ground) { screen, display in
            screen.fill(Path(display), with: .linearGradient(Gradient(colors: [Color(hex: 0x1D2B6B), Color(hex: 0x2C43A8)]),
                                                             startPoint: display.origin, endPoint: CGPoint(x: display.maxX, y: display.maxY)))
            if let xcode {
                screen.draw(screen.resolve(Image(nsImage: xcode).interpolation(.high)), in: CGRect(x: 128, y: 69, width: 44, height: 44))
            } else {
                screen.fill(Path(roundedRect: CGRect(x: 132, y: 73, width: 36, height: 36), cornerRadius: 9, style: .continuous),
                            with: .linearGradient(Gradient(colors: [Color(hex: 0x45B0FF), Color(hex: 0x1668E3)]),
                                                  startPoint: CGPoint(x: 150, y: 73), endPoint: CGPoint(x: 150, y: 109)))
                screen.symbol("hammer.fill", 150, 91, size: 17, .white)
            }
            screen.box(115, 117, 70, 7, 3.5, .white.opacity(0.22))
            if built > 0 {
                screen.box(115, 117, 70 * built, 7, 3.5, Color(hex: 0x7CCBFF))
                screen.box(115, 117, 70 * built, 7, 3.5, green.opacity(succeeded))
            }
            let steps: [(String, Double)] = [("hammer.fill", ramp(time, 0.3, 0.5)), ("arrow.down.to.line", ramp(time, 2.1, 2.4)), ("play.fill", opened)]
            for (index, step) in steps.enumerated() {
                screen.symbol(step.0, 132 + CGFloat(index) * 18, 137.5, size: 8.5, .white.opacity(0.3 + 0.7 * step.1 * kept))
            }
        }
        context.badge("wifi", 221, 62, ground.route, ground)

        // The iPhone: its home screen, the app arriving, then the app itself.
        context.device(phone, radius: 16, ground) { screen, display in
            screen.fill(Path(display), with: .linearGradient(Gradient(colors: [Color(hex: 0x5B7BFF), Color(hex: 0x9B6BFF)]),
                                                             startPoint: CGPoint(x: display.midX, y: display.minY),
                                                             endPoint: CGPoint(x: display.midX, y: display.maxY)))
            for (row, y) in [68.0, 86, 104, 122].enumerated() {
                for (column, x) in [580.0, 596, 612].enumerated() where (row, column) != (2, 1) {
                    screen.box(x, y, 12, 12, 3.5, .white.opacity(0.38))
                }
            }
            screen.box(578, 147, 48, 16, 6, .white.opacity(0.25))
            for x in [583.0, 597, 611] { screen.box(x, 150, 10, 10, 3, .white.opacity(0.6)) }
            if landed > 0 {
                var icon = screen
                icon.opacity = landed
                appIcon(icon, slot, radius: 3.5)
            }
            if installing > 0 {
                screen.box(slot.minX, slot.minY, 12, 12, 3.5, night.opacity(0.55 * installing))
                var ring = Path()
                ring.addArc(center: CGPoint(x: slot.midX, y: slot.midY), radius: 4, startAngle: .degrees(-90),
                            endAngle: .degrees(-90 + 360 * max(installed, 0.02)), clockwise: false)
                screen.stroke(ring, with: .color(.white.opacity(installing)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            }
            // The app opens out of its icon.
            if opened > 0, kept > 0 {
                var app = screen
                app.opacity = min(1, opened * 2.5) * kept
                app.translateBy(x: display.midX, y: slot.midY + (display.midY - slot.midY) * opened)
                app.scaleBy(x: 0.2 + 0.8 * opened, y: 0.2 + 0.8 * opened)
                let width = display.width, height = display.height
                app.translateBy(x: -width / 2, y: -height / 2)
                app.clip(to: Path(roundedRect: CGRect(x: 0, y: 0, width: width, height: height), cornerRadius: 12.5, style: .continuous))
                app.box(0, 0, width, height, 0, .white)
                app.fill(Path(CGRect(x: 0, y: 0, width: width, height: height * 0.42)),
                         with: .linearGradient(Gradient(colors: [orange, pink]), startPoint: .zero, endPoint: CGPoint(x: width, y: height * 0.42)))
                app.dot(width / 2, height * 0.235, width * 0.2, .white.opacity(0.92))
                app.box(width * 0.14, height * 0.5, width * 0.72, height * 0.055, height * 0.028, Color(hex: 0xC9D1E0))
                app.box(width * 0.14, height * 0.61, width * 0.5, height * 0.055, height * 0.028, Color(hex: 0xDDE3EE))
                app.box(width * 0.14, height * 0.76, width * 0.72, height * 0.11, height * 0.055, pink)
            }
            screen.box(593, 52, 18, 5.5, 2.75, night)
        }
        context.badge("cellularbars", 634, 48, Color(hex: 0x30A46C), ground)

        // The app on its way.
        if parcel > 0, let point = route.trimmedPath(from: 0, to: max(sent, 0.001)).currentPoint {
            var layer = context
            layer.opacity = parcel
            let size = 27 * (0.6 + 0.4 * ramp(time, 2.1, 2.4))
            layer.fill(Path(roundedRect: CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size),
                            cornerRadius: size * 0.31, style: .continuous), with: .color(ground.edge))
            appIcon(layer, CGRect(x: point.x - size * 0.41, y: point.y - size * 0.41, width: size * 0.82, height: size * 0.82), radius: size * 0.24)
        }
        context.label("Home Wi‑Fi", 150, 194, ground)
        context.label("Mobile data", 602, 196, ground)
    }
}

// MARK: AXe Server

/// AXe Server: a simulator runs on the Mac and shows on an iPhone and on an iPhone Duo, where it sits beside a
/// coding agent. A finger on the iPhone drags the list and every screen moves with it; then it touches a row,
/// the touch lands on the Mac, and what the app does next shows everywhere.
struct ServerIllustration: View {
    private static let toPhone = Ground.curve([204, 100, 250, 100, 270, 72, 318, 72])
    private static let toDuo = Ground.curve([204, 128, 280, 128, 320, 196, 442, 168])
    private static let phone = CGRect(x: 322, y: 22, width: 52, height: 104)
    private static let duo = CGRect(x: 446, y: 58, width: 244, height: 134)

    var body: some View {
        Loop(period: StreamStory.period, still: StreamStory.still) { time in
            Canvas { context, _ in
                Self.draw(&context, time: time)
            }
            .frame(width: WelcomePicture.size.width, height: WelcomePicture.size.height)
        }
        .accessibilityElement()
        .accessibilityLabel("A simulator on the Mac shows on an iPhone and on an iPhone Duo beside a coding agent. A finger on the iPhone scrolls it on every screen.")
    }

    private static func draw(_ context: inout GraphicsContext, time: Double) {
        let ground = Ground.of(context.environment.colorScheme)
        let story = StreamStory(time: time)
        context.map(ground)
        context.dot(130, 116, 100, ground.route.opacity(0.1))
        context.route(toPhone, ground, time: time)
        context.route(toDuo, ground, time: time + 0.4)
        context.simulatorMac(x: 60, ground, story, late: StreamStory(time: max(time - 0.14, 0)))
        context.badge("house.fill", 201, 62, ground.route, ground)

        // The iPhone, with the finger that does the scrolling.
        context.device(phone, radius: 13, rim: 3.5, ground) { screen, display in
            screen.feed(display, radius: 10, story)
            screen.touch(display.midX, display.minY + display.height * story.fingerY, radius: 5, story.finger, ripple: story.ripple)
        }

        // The iPhone Duo, open and on its side: the simulator on one half, a coding agent on the other.
        context.device(duo, radius: 15, ground) { screen, display in
            screen.fill(Path(display), with: .color(Color(hex: 0x14162B)))
            screen.box(display.minX, display.minY, 117, display.height, 0, Color(hex: 0x0A0B18))
            screen.box(567.25, display.minY, 1.5, display.height, 0, .white.opacity(0.14))
            screen.box(481, 65, 55, 120, 11, Color(hex: 0x2E3150))
            screen.feed(CGRect(x: 483, y: 67, width: 51, height: 116), radius: 9, story)
            agent(screen, time: time)
        }
        context.label("Simulator on this Mac", 130, 196, ground)
        context.label("iPhone", 348, 146, ground)
        context.label("iPhone Duo, beside your agent", 568, 214, ground)
    }

    /// The agent's half of the Duo: what it was asked, its answer being written, the change it makes.
    private static func agent(_ screen: GraphicsContext, time: Double) {
        let kept = 1 - ramp(time, 9.4, 9.8)
        let grey = Color(hex: 0xA6ACCB)
        screen.box(610, 71, 68, 17, 8.5, Color(hex: 0x2F7BF6))
        screen.box(618, 77.5, 52, 4, 2, .white.opacity(0.95))
        // It thinks, with a dot that breathes, then writes.
        let working = time < 4.6 ? 0.55 + 0.45 * sin(time * 5) : 1
        screen.dot(582, 101, 4, orange.opacity(working))
        screen.box(591, 99, 70 * ramp(time, 0.8, 1.6) * kept, 4, 2, grey)
        screen.box(578, 109, 92 * ramp(time, 1.6, 2.4) * kept, 4, 2, grey.opacity(0.7))
        let change = ramp(time, 2.5, 2.8) * kept
        if change > 0 {
            screen.box(578, 120, 100, 36, 6, Color(hex: 0x0A0B18).opacity(change))
            let lines: [(CGFloat, Color, Double)] = [(64, green, 2.8), (42, Color(hex: 0xFF5F57), 3.4), (74, green, 4.0)]
            for (index, line) in lines.enumerated() {
                let written = ramp(time, line.2, line.2 + 0.5) * kept
                guard written > 0 else { continue }
                let y = 126 + CGFloat(index) * 10
                screen.box(584, y + 0.5, 3, 3, 1, line.1)
                screen.box(591, y, line.0 * written, 4, 2, line.1.opacity(0.85))
            }
        }
        // Where the next thing to ask it is typed.
        screen.stroke(Path(roundedRect: CGRect(x: 578, y: 166, width: 100, height: 14), cornerRadius: 7), with: .color(Color(hex: 0x3A3E63)), lineWidth: 1.2)
        var prompt = Path()
        prompt.move(to: CGPoint(x: 585, y: 170))
        prompt.addLine(to: CGPoint(x: 588.5, y: 173))
        prompt.addLine(to: CGPoint(x: 585, y: 176))
        screen.stroke(prompt, with: .color(grey), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        if time.truncatingRemainder(dividingBy: 1) < 0.5 {
            screen.box(593, 169.5, 1.6, 7, 0, .white)
        }
    }
}

// MARK: Simulators from another Mac

/// Simulators from another Mac: a simulator on one Mac opens in a window on this one. The pointer here drags
/// the list and both move; then it clicks a row, the click lands on the simulator there, and both show what
/// the app does next.
struct ViewerIllustration: View {
    private static let route = Ground.curve([204, 114, 270, 114, 290, 176, 338, 176, 386, 176, 376, 118, 434, 118])
    private static let window = CGRect(x: 494, y: 63, width: 92, height: 108)
    private static let app = CGRect(x: 519, y: 78.5, width: 42, height: 88)

    var body: some View {
        Loop(period: StreamStory.period, still: StreamStory.still) { time in
            Canvas { context, _ in
                Self.draw(&context, time: time)
            }
            .frame(width: WelcomePicture.size.width, height: WelcomePicture.size.height)
        }
        .accessibilityElement()
        .accessibilityLabel("A simulator on one Mac shows in a window on another and scrolls in step with it. A click in the window reaches the simulator.")
    }

    private static func draw(_ context: inout GraphicsContext, time: Double) {
        let ground = Ground.of(context.environment.colorScheme)
        let story = StreamStory(time: time)
        context.map(ground)
        context.route(route, ground, time: time, beads: 3)
        context.simulatorMac(x: 60, ground, story, late: StreamStory(time: max(time - 0.14, 0)))

        // This Mac, a laptop.
        context.fill(Path(ellipseIn: CGRect(x: 440, y: 187, width: 200, height: 9)), with: .color(ground.shadow))
        context.box(437, 49, 206, 136, 13, ground.edge)
        context.box(415, 177, 250, 15, 7.5, ground.edge)
        context.box(440, 52, 200, 128, 10, navy)
        context.box(418, 180, 244, 9, 4.5, Color(hex: 0xC3C9D6))
        context.box(518, 180, 44, 3.5, 1.75, Color(hex: 0x9AA2B5))
        let display = CGRect(x: 445, y: 57, width: 190, height: 118)
        var screen = context
        screen.clip(to: Path(roundedRect: display, cornerRadius: 5.5))
        screen.fill(Path(display), with: .linearGradient(Gradient(colors: [Color(hex: 0x1FA8C9), Color(hex: 0x3B6BE8)]),
                                                         startPoint: display.origin, endPoint: CGPoint(x: display.maxX, y: display.maxY)))
        screen.box(display.minX, display.minY, display.width, 5, 0, .white.opacity(0.24))
        // The window the simulator shows in: a title bar with its three buttons, and the simulator under it.
        var pane = screen
        pane.clip(to: Path(roundedRect: window, cornerRadius: 6))
        pane.fill(Path(window), with: .color(Color(hex: 0x14162B)))
        pane.box(window.minX, window.minY, window.width, 11, 0, Color(hex: 0xF1F2F6))
        for (index, color) in [Color(hex: 0xFF5F57), Color(hex: 0xFEBC2E), Color(hex: 0x28C840)].enumerated() {
            pane.dot(window.minX + 7 + CGFloat(index) * 5.5, window.minY + 5.5, 1.7, color)
        }
        pane.box(window.midX - 14, window.minY + 4, 28, 3, 1.5, Color(hex: 0xB9C0D4))
        pane.box(app.minX - 2, app.minY - 2, app.width + 4, app.height + 4, 9, Color(hex: 0x2E3150))
        pane.feed(app, radius: 7, story)
        // The pointer, and the press under it.
        let tip = CGPoint(x: app.midX + 3, y: app.minY + app.height * story.fingerY)
        screen.touch(tip.x, tip.y, radius: 4.5, story.finger, ripple: story.ripple)
        var arrow = Path()
        for (index, corner) in [(0.0, 0.0), (0, 13), (3.6, 9.8), (6, 15), (8, 14), (5.7, 9), (10, 9)].enumerated() {
            let point = CGPoint(x: tip.x + corner.0, y: tip.y + corner.1)
            if index == 0 { arrow.move(to: point) } else { arrow.addLine(to: point) }
        }
        arrow.closeSubpath()
        screen.fill(arrow, with: .color(.black))
        screen.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: 1.1, lineJoin: .round))

        context.label("Simulator on the other Mac", 130, 196, ground)
        context.label("In a window on this Mac", 540, 208, ground)
    }
}

// MARK: The menu bar

/// The last page: this Mac's menu bar, the icon in it, and the menu opening under the icon.
struct MenuBarIllustration: View {
    var body: some View {
        Loop(period: 6, still: 3) { time in
            let open = ramp(time, 1.2, 1.7) * (1 - ramp(time, 5.0, 5.5))
            let ring = time < 1.4 ? time.truncatingRemainder(dividingBy: 0.7) / 0.7 : 1
            ZStack(alignment: .top) {
                LinearGradient(colors: [Color(hex: 0x3B6BE8), Color(hex: 0x9B5DE8)], startPoint: .topLeading, endPoint: .bottomTrailing)
                // Something on the desktop behind: a window, out of focus.
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.white.opacity(0.12))
                    .frame(width: 300, height: 190)
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 9) {
                            HStack(spacing: 5) {
                                ForEach(0..<3, id: \.self) { _ in Circle().fill(.white.opacity(0.3)).frame(width: 7, height: 7) }
                            }
                            .padding(.bottom, 6)
                            ForEach([150.0, 210, 120, 180, 90], id: \.self) { width in
                                Capsule().fill(.white.opacity(0.14)).frame(width: width, height: 6)
                            }
                        }
                        .padding(14)
                    }
                    .position(x: 190, y: 150)
                Rectangle().fill(.black.opacity(0.2)).frame(height: 30)
                HStack(spacing: 16) {
                    Image(systemName: "apple.logo")
                    ForEach([34.0, 22, 26, 30], id: \.self) { width in
                        Capsule().fill(.white.opacity(0.75)).frame(width: width, height: 4)
                    }
                    Spacer()
                    Image(systemName: "wifi")
                    Image(systemName: "battery.75percent")
                    ServiceKind.server.glyph(size: 17)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.18 + 0.14 * open)))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(.white.opacity(0.8 * (1 - ring)), lineWidth: 2)
                            .scaleEffect(1 + 0.45 * ring))
                        .overlay(alignment: .top) {
                            menu.fixedSize().opacity(open).offset(y: 36 - 6 * (1 - open))
                        }
                    Image(systemName: "magnifyingglass")
                    Image(systemName: "switch.2")
                    Capsule().fill(.white.opacity(0.75)).frame(width: 44, height: 4)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 18)
                .frame(height: 30)
            }
            .frame(width: WelcomePicture.size.width, height: WelcomePicture.size.height)
            .clipped()
        }
        .accessibilityElement()
        .accessibilityLabel("The AXe icon in the menu bar, with its menu open.")
    }

    /// The menu, in miniature: the two services with their switches, and the lines under them.
    private var menu: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(ServiceKind.allCases, id: \.self) { kind in
                HStack(spacing: 8) {
                    GlyphTile(kind: kind, size: 26)
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(Color(nsColor: .labelColor).opacity(0.75)).frame(width: 72, height: 4.5)
                        HStack(spacing: 4) {
                            Circle().fill(Color(nsColor: .systemGreen)).frame(width: 5, height: 5)
                            Capsule().fill(Color(nsColor: .tertiaryLabelColor)).frame(width: 44, height: 3.5)
                        }
                    }
                    Spacer()
                    Capsule().fill(Color.accentColor).frame(width: 26, height: 15)
                        .overlay(alignment: .trailing) { Circle().fill(.white).padding(2) }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            }
            Divider().padding(.vertical, 2)
            ForEach([64.0, 48, 30], id: \.self) { width in
                Capsule().fill(Color(nsColor: .secondaryLabelColor).opacity(0.6)).frame(width: width, height: 4).padding(.leading, 8).padding(.vertical, 3)
            }
        }
        .padding(9)
        .frame(width: 216)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .windowBackgroundColor))
            .shadow(color: .black.opacity(0.3), radius: 12, y: 5))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}
