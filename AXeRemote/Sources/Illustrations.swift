import RemoteCore
import SwiftUI

// The pictures in the welcome window. Each one moves a little, to show what the feature does:
// a simulator crossing to the iPhone, the iPhone leaving home with Xcode still attached, the menu opening.
// With Reduce Motion on, each holds still on the frame that says the most.

private let navy = Color(red: 0.09, green: 0.14, blue: 0.36)
private let screenBlue = Color(red: 0.17, green: 0.26, blue: 0.64)
private let sky = Color(red: 0.49, green: 0.76, blue: 1.0)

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
        if reduceMotion {
            content(still)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30)) { clock in
                content(clock.date.timeIntervalSince(began).truncatingRemainder(dividingBy: period))
            }
        }
    }
}

private struct MacPicture: View {
    var body: some View {
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(navy)
                .frame(width: 116, height: 74)
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(screenBlue).padding(7))
            Rectangle().fill(navy).frame(width: 5, height: 9)
            Capsule().fill(navy).frame(width: 36, height: 3.5)
        }
    }
}

private struct PhonePicture<Screen: View>: View {
    @ViewBuilder let screen: Screen

    var body: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color(nsColor: .windowBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color(nsColor: .tertiaryLabelColor), lineWidth: 2))
            .frame(width: 48, height: 84)
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.45))
                    .overlay(screen.clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous)))
                    .padding(.horizontal, 7)
                    .padding(.top, 8)
                    .padding(.bottom, 14)
            )
            .overlay(alignment: .bottom) { Circle().fill(Color(nsColor: .tertiaryLabelColor)).frame(width: 5, height: 5).padding(.bottom, 5) }
    }
}

/// A simulator's screen in miniature.
private struct MiniApp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            RoundedRectangle(cornerRadius: 1.5).fill(.white.opacity(0.95)).frame(height: 9)
            RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.75)).frame(width: 18, height: 3)
            RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.55)).frame(width: 13, height: 3)
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(sky)
    }
}

/// AXe Server: a simulator on the Mac crosses to the iPhone and opens there.
struct ServerIllustration: View {
    var body: some View {
        Loop(period: 5, still: 3) { time in
            let travel = ramp(time, 0.5, 1.7)
            let arrived = ramp(time, 1.5, 2.0) * (1 - ramp(time, 4.2, 4.8))
            ZStack {
                // The link, its dashes marching towards the iPhone.
                Path { path in
                    path.move(to: CGPoint(x: 178, y: 50))
                    path.addLine(to: CGPoint(x: 290, y: 50))
                }
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 7], dashPhase: -time * 18))

                MacPicture()
                    .overlay(alignment: .top) {
                        // The simulator, running on the Mac.
                        MiniApp()
                            .frame(width: 20, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            .padding(.top, 21)
                    }
                    .position(x: 112, y: 62)

                PhonePicture { MiniApp().opacity(arrived) }
                    .position(x: 320, y: 60)

                // A copy of it on its way across.
                MiniApp()
                    .frame(width: 14, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                    .opacity(ramp(time, 0.4, 0.7) * (1 - ramp(time, 1.6, 1.9)))
                    .position(x: 150 + 150 * travel, y: 50)
            }
            .frame(width: 430, height: 124)
        }
        .accessibilityElement()
        .accessibilityLabel("A simulator on the Mac appears on an iPhone.")
    }
}

/// Wireless Bridge: the iPhone leaves home, and Xcode's connection goes with it.
struct BridgeIllustration: View {
    var body: some View {
        Loop(period: 7, still: 3.5) { time in
            let away = ramp(time, 1.3, 2.6) * (1 - ramp(time, 5.2, 6.4))
            let phone = 226 + 140 * away
            ZStack {
                // Home: where the Wi-Fi reaches.
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.accentColor.opacity(0.07))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                    .frame(width: 236, height: 122)
                    .position(x: 150, y: 66)
                Label("Home Wi‑Fi", systemImage: "wifi")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor.opacity(0.85))
                    .position(x: 84, y: 16)

                // Xcode's connection: it stretches, and holds.
                Path { path in
                    path.move(to: CGPoint(x: 152, y: 62))
                    path.addLine(to: CGPoint(x: phone - 28, y: 62))
                }
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 6], dashPhase: -time * 14))

                MacPicture()
                    .scaleEffect(0.82)
                    .position(x: 96, y: 72)

                Circle()
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 1.6))
                    .overlay(Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.accentColor))
                    .frame(width: 24, height: 24)
                    .position(x: (152 + phone - 28) / 2, y: 62)

                PhonePicture { sky.opacity(0.55) }
                    .scaleEffect(0.82)
                    .position(x: phone, y: 68)

                // What the iPhone is on: home Wi-Fi, then mobile data.
                ZStack {
                    Image(systemName: "wifi").opacity(1 - away)
                    Image(systemName: "antenna.radiowaves.left.and.right").opacity(away)
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .position(x: phone, y: 20)

                Text("Away")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .opacity(away)
                    .position(x: 366, y: 116)
            }
            .frame(width: 430, height: 132)
        }
        .accessibilityElement()
        .accessibilityLabel("An iPhone leaves home Wi‑Fi and Xcode stays connected to it.")
    }
}

/// The last page: the icon in the menu bar, and the menu opening under it.
struct MenuBarIllustration: View {
    var body: some View {
        Loop(period: 6, still: 3) { time in
            let open = ramp(time, 1.2, 1.7) * (1 - ramp(time, 5.0, 5.5))
            let ring = time < 1.4 ? time.truncatingRemainder(dividingBy: 0.7) / 0.7 : 1
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.45))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
                    .frame(width: 400, height: 40)
                HStack(spacing: 14) {
                    Image(systemName: "wifi")
                    Image(systemName: "battery.75percent")
                    ServiceKind.server.glyph(size: 17)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor.opacity(0.14 + 0.1 * open)))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.5 * (1 - ring)), lineWidth: 2)
                            .scaleEffect(1 + 0.45 * ring))
                    Image(systemName: "magnifyingglass")
                }
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
                .padding(.trailing, 16)
                .frame(height: 40)

                // The menu, in miniature.
                VStack(spacing: 5) {
                    ForEach(ServiceKind.allCases, id: \.self) { kind in
                        HStack(spacing: 6) {
                            GlyphTile(kind: kind, size: 18)
                            VStack(alignment: .leading, spacing: 2.5) {
                                Capsule().fill(Color(nsColor: .secondaryLabelColor)).frame(width: 46, height: 3.5)
                                HStack(spacing: 3) {
                                    Circle().fill(Color(nsColor: .systemGreen)).frame(width: 4, height: 4)
                                    Capsule().fill(Color(nsColor: .tertiaryLabelColor)).frame(width: 26, height: 3)
                                }
                            }
                            Spacer()
                            Capsule().fill(Color.accentColor).frame(width: 18, height: 10)
                                .overlay(alignment: .trailing) { Circle().fill(.white).padding(1.5) }
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                    }
                }
                .padding(7)
                .frame(width: 150)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .windowBackgroundColor))
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
                .opacity(open)
                .offset(x: -8, y: 44 - 6 * (1 - open))
            }
            .frame(width: 400, height: 126, alignment: .top)
        }
        .accessibilityElement()
        .accessibilityLabel("The AXe Remote icon in the menu bar, with its menu open.")
    }
}
