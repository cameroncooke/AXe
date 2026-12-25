import MirrorCore
import MirrorProtocol
import MirrorSession
import MirrorUI
import SwiftUI

/// What there is to know about the simulator on screen, as a sheet over its picture: its name, the
/// kind of device, its iOS version to the build, its screen and its ID, and under them how this
/// device reaches the Mac. The picture goes on behind it. Opened with the Info button.
///
/// A Mac with an older AXe names no iOS version or screen scale; those rows are then left out.
public struct SimulatorInfoSheet: View {
    public let session: StreamSession
    public let macName: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var copiedTimer: Task<Void, Never>?

    public var body: some View {
        NavigationStack {
            List {
                if let showing = session.showing {
                    Section {
                        ForEach(SimulatorFacts.simulator(session), id: \.id) { fact($0.name, $0.value, id: $0.id) }
                        if !showing.udid.isEmpty {
                            // On one line, however narrow the sheet: an ID broken in two is hard to read.
                            LabeledContent("ID") {
                                Text(showing.udid)
                                    .font(.footnote.monospaced())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.5)
                                    .textSelection(.enabled)
                            }
                            .accessibilityIdentifier("info.udid")
                            Button(action: { copy(showing.udid) }) {
                                Label(copied ? "Copied" : "Copy ID", systemImage: copied ? "checkmark" : "doc.on.doc")
                            }
                            .accessibilityIdentifier("info.copyID")
                        }
                    }
                }
                Section("Connection") {
                    ForEach(SimulatorFacts.connection(session, macName: macName), id: \.id) { fact($0.name, $0.value, id: $0.id) }
                }
            }
            .navigationTitle("Simulator")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .barTrailing) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("info.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    /// One fact, or nothing when the Mac did not say.
    @ViewBuilder
    private func fact(_ label: String, _ value: String, id: String) -> some View {
        if !value.isEmpty {
            LabeledContent(label) {
                Text(value).textSelection(.enabled).multilineTextAlignment(.trailing)
            }
            .accessibilityIdentifier("info.\(id)")
        }
    }

    private func copy(_ udid: String) {
        MirrorPlatform.current.copy(udid)
        copiedTimer?.cancel()
        copied = true
        copiedTimer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    public init(session: StreamSession, macName: String) {
        self.session = session
        self.macName = macName
    }
}

/// What there is to say of the simulator on screen and of the connection to its Mac, for every
/// screen that lists it: the sheet on an iPhone, the inspector of a Mac window. A fact the Mac
/// did not give has an empty value, and is left out by whoever lists them.
@MainActor
public enum SimulatorFacts {
    public typealias Fact = (id: String, name: String, value: String)

    public static func simulator(_ session: StreamSession) -> [Fact] {
        guard let showing = session.showing else { return [] }
        var facts: [Fact] = [
            ("name", "Name", showing.name),
            ("device", "Device", showing.model),
            ("version", "Version", MirrorViewerRules.versionLine(os: showing.os, build: showing.osBuild)),
        ]
        if let screen = session.screen {
            facts.append(("screen", "Screen", MirrorViewerRules.screenLine(width: screen.width, height: screen.height, scale: showing.scale) ?? ""))
        }
        facts.append(("fold", "Fold", session.screenLine ?? ""))
        return facts
    }

    public static func connection(_ session: StreamSession, macName: String) -> [Fact] {
        [("mac", "Mac", macName), ("route", "Route", route(session)), ("picture", "Picture", picture(session))]
    }

    /// "Direct" or "Relay", with the round trip once it has been measured.
    private static func route(_ session: StreamSession) -> String {
        let stats = session.stats
        guard !stats.route.isEmpty else { return "" }
        return stats.roundTripMs > 0 ? "\(stats.route), \(stats.roundTripMs) ms" : stats.route
    }

    /// The size of the video, in pixels, and its frame rate while the picture is moving.
    private static func picture(_ session: StreamSession) -> String {
        let size = session.videoSize
        guard size.width > 0, size.height > 0 else { return "" }
        let pixels = "\(Int(size.width)) × \(Int(size.height)) pixels"
        return session.stats.framesPerSecond > 0 ? "\(pixels), \(session.stats.framesPerSecond) fps" : pixels
    }
}
