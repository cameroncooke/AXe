import AppKit
import RemoteCore
import SwiftUI

/// A display with an iPhone in front of it: the app's mark, in the menu bar and beside AXe Server.
struct ServerGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 18
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit) }
        var path = Path()
        // The display, open where the iPhone stands in front of it.
        path.move(to: point(9.6, 11.6))
        path.addLine(to: point(3.2, 11.6))
        path.addArc(tangent1End: point(1.6, 11.6), tangent2End: point(1.6, 10), radius: 1.5 * unit)
        path.addLine(to: point(1.6, 4.6))
        path.addArc(tangent1End: point(1.6, 3), tangent2End: point(3.2, 3), radius: 1.5 * unit)
        path.addLine(to: point(12.4, 3))
        path.addArc(tangent1End: point(14, 3), tangent2End: point(14, 4.6), radius: 1.5 * unit)
        path.addLine(to: point(14, 5.4))
        // Its stand.
        path.move(to: point(6.6, 11.6))
        path.addLine(to: point(6.6, 14.2))
        path.move(to: point(4.4, 14.4))
        path.addLine(to: point(9.4, 14.4))
        // The iPhone.
        path.addRoundedRect(in: CGRect(x: rect.minX + 11.4 * unit, y: rect.minY + 7.2 * unit, width: 5 * unit, height: 8.4 * unit),
                            cornerSize: CGSize(width: 1.3 * unit, height: 1.3 * unit))
        return path
    }
}

/// A suspension bridge, beside Wireless Bridge.
struct BridgeGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 18
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit) }
        var path = Path()
        path.move(to: point(1.6, 13))
        path.addLine(to: point(16.4, 13))
        path.move(to: point(2.6, 13))
        path.addQuadCurve(to: point(15.4, 13), control: point(9, 0.4))
        for (x, top) in [(5.6, 9.1), (9, 6.9), (12.4, 9.1)] {
            path.move(to: point(x, top))
            path.addLine(to: point(x, 13))
        }
        return path
    }
}

extension ServiceKind {
    @ViewBuilder func glyph(size: CGFloat, weight: CGFloat = 1.35) -> some View {
        let style = StrokeStyle(lineWidth: weight * size / 18, lineCap: .round, lineJoin: .round)
        switch self {
        case .server: ServerGlyph().stroke(style: style).frame(width: size, height: size)
        case .bridge: BridgeGlyph().stroke(style: style).frame(width: size, height: size)
        }
    }

    var isBeta: Bool { self == .bridge }
}

extension Tone {
    var color: Color {
        switch self {
        case .off: Color(nsColor: .tertiaryLabelColor)
        case .good: Color(nsColor: .systemGreen)
        case .busy: Color(nsColor: .systemBlue)
        case .warn: Color(nsColor: .systemOrange)
        case .bad: Color(nsColor: .systemRed)
        }
    }

    /// The status word in the tone's colour, darkened enough to read as text.
    var text: Color {
        switch self {
        case .off: Color(nsColor: .secondaryLabelColor)
        case .good: Color("ToneGood")
        case .busy: Color("ToneBusy")
        case .warn: Color("ToneWarn")
        case .bad: Color("ToneBad")
        }
    }
}

struct BetaBadge: View {
    var body: some View {
        Text("BETA")
            .font(.system(size: 9, weight: .semibold))
            .kerning(0.5)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(nsColor: .tertiaryLabelColor), lineWidth: 1))
            .accessibilityLabel("Beta")
    }
}

/// The rounded square a service's glyph sits in.
struct GlyphTile: View {
    let kind: ServiceKind
    var active = true
    var size: CGFloat = 34

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24)
            .fill(active ? Color.accentColor.opacity(0.13) : Color(nsColor: .quaternaryLabelColor).opacity(0.5))
            .frame(width: size, height: size)
            .overlay(kind.glyph(size: size * 0.6).foregroundStyle(active ? Color.accentColor : Color(nsColor: .secondaryLabelColor)))
            .accessibilityHidden(true)
    }
}

/// A status dot. It breathes while the service is in use, unless motion is reduced.
struct StatusDot: View {
    let tone: Tone
    var pulses = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(tone.color)
            .frame(width: 7, height: 7)
            .opacity(dim ? 0.35 : 1)
            .onChange(of: pulses && !reduceMotion, initial: true) { _, on in
                if on {
                    withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
                } else {
                    withAnimation(.default) { dim = false }
                }
            }
            .accessibilityHidden(true)
    }
}

enum AppIcon {
    @MainActor static var image: NSImage { NSApp.applicationIconImage }
}

extension View {
    /// Reports the view's size now and each time it changes.
    func onSize(_ changed: @escaping @MainActor (CGSize) -> Void) -> some View {
        onGeometryChange(for: CGSize.self, of: \.size) { size in
            MainActor.assumeIsolated { changed(size) }
        }
    }
}
