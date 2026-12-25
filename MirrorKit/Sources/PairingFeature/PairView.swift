import AVFoundation
import MirrorCore
import MirrorProtocol
import MirrorSession
import MirrorUI
import SwiftUI

/// Pairs this device with a Mac: scan the QR code the Mac shows, or type its code. The Macs on this
/// network are listed, to ask one for its code; being listed pairs nothing (see `NearbyMacs`).
public struct PairView: View {
    public let model: MirrorModel
    @Environment(\.dismiss) private var dismiss

    private enum Way: String, CaseIterable { case nearby = "Nearby", scan = "Scan", type = "Type the code" }
    private enum Stage: Equatable { case entering, working, failed(String), paired(PairedHost) }

    @State private var way: Way = .nearby
    @State private var nearby = NearbyMacs()
    @State private var typed = ""
    @State private var stage: Stage = .entering
    /// The pairing under way, so that Cancel can stop it.
    @State private var pairing: Task<Void, Never>?
    @FocusState private var typing: Bool

    public var body: some View {
        NavigationStack {
            Group {
                if case .paired(let host) = stage {
                    paired(host)
                } else {
                    entry
                }
            }
            .navigationTitle("Pair with your Mac")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if case .paired = stage {
                        EmptyView()
                    } else {
                        Button("Cancel") {
                            pairing?.cancel()
                            dismiss()
                        }
                    }
                }
            }
        }
    }

    private var entry: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Text("In AXe on your Mac, choose Pair a Device, or run")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Text("axe remote pair")
                        .font(.title3.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                    Text("It shows a QR code and a ten-character code. Either works once, for ten minutes.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Picker("How to find the Mac", selection: $way) {
                    ForEach(ways, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(stage == .working)

                switch way {
                case .nearby: nearbyList
                case .scan: scanner
                case .type: typedEntry
                }

                if stage == .working {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Looking for your Mac. This can take a few seconds.")
                            .font(.subheadline)
                    }
                    .accessibilityElement(children: .combine)
                }
                if case .failed(let message) = stage {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(20)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        // The network is looked at only while the list of nearby Macs is on screen.
        .task(id: way) {
            if way == .nearby { nearby.start(excluding: MirrorPlatform.current.deviceName()) } else { nearby.stop() }
        }
        .onDisappear { nearby.stop() }
    }

    /// A platform with no scanner, or no camera, is not offered one.
    private var ways: [Way] {
        MirrorPlatformViews.current.codeScanner != nil && MirrorPlatform.current.hasCamera() ? Way.allCases : [.nearby, .type]
    }

    /// The Macs on this network with AXe Server on. Choosing one asks it for a code, which it shows
    /// on its own screen; the code is then typed here, which is what pairs.
    private var nearbyList: some View {
        VStack(alignment: .leading, spacing: 10) {
            if nearby.looking == .notAllowed {
                Label("AXe Mirror is not allowed to look on this network.", systemImage: "wifi.exclamationmark")
                    .font(.subheadline.weight(.semibold))
                Text("Allow Local Network for AXe Mirror in Settings. A code works either way: scan it or type it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let settings = URL(string: "app-settings:") {
                    Button("Open Settings") { MirrorPlatform.current.open(settings) { _ in } }
                }
            } else if nearby.macs.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking for Macs on this network")
                        .font(.subheadline)
                }
                .accessibilityElement(children: .combine)
                Text("A Mac is listed while AXe Server is on. A Mac with an older AXe, or one somewhere else, is not listed and needs only its code: scan it or type it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(nearby.macs) { mac in
                        Button {
                            ask(mac)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "desktopcomputer")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 30)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mac.name).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                    Text("Ask it for a code").font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                if nearby.asking == mac.name {
                                    ProgressView()
                                } else {
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(nearby.asking != nil || stage == .working)
                        .accessibilityIdentifier("pair.nearby.\(mac.name)")
                        if mac.id != nearby.macs.last?.id { Divider().padding(.leading, 56) }
                    }
                }
                .background(Color.fieldBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text("Nothing is paired by choosing a Mac. It shows a code on its own screen, and typing that code here is what pairs.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let answer = nearby.answer, answer.shown == nil {
                Label(answer.note, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Asks a Mac for its code. Whatever it says, a code is what comes next, so the field for it is shown.
    private func ask(_ mac: NearbyMacs.Mac) {
        Task {
            guard await nearby.ask(mac, as: MirrorPlatform.current.deviceName()) != nil else { return }
            if case .failed = stage { stage = .entering }
            way = .type
        }
    }

    private var scanner: some View {
        (MirrorPlatformViews.current.codeScanner?(stage != .working) { text in
            guard stage == .entering || isFailed else { return }
            submit(text)
        } ?? AnyView(EmptyView()))
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.quaternary))
        .accessibilityLabel("Camera, looking for the pairing QR code")
    }

    private var isFailed: Bool { if case .failed = stage { return true } else { return false } }

    private var typedEntry: some View {
        VStack(spacing: 14) {
            if let answer = nearby.answer, answer.shown != nil {
                Text(answer.note)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("pair.nearby.note")
            }
            TextField("XXXXX-XXXXX", text: $typed)
                .font(.title2.monospaced())
                .multilineTextAlignment(.center)
                .codeEntry()
                .focused($typing)
                .padding(.vertical, 12)
                .background(Color.fieldBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onSubmit { if MirrorPairingCode.normalise(typed) != nil { submit(typed) } }
                .accessibilityIdentifier("pair.code")
            Button {
                submit(typed)
            } label: {
                Text("Pair").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(MirrorPairingCode.normalise(typed) == nil || stage == .working)
            .accessibilityIdentifier("pair.submit")
        }
        .onAppear { typing = true }
    }

    private func paired(_ host: PairedHost) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("Paired with \(host.name)")
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            VStack(spacing: 6) {
                Text("To use its simulators from here, turn on AXe Server in AXe on your Mac. Without the app, run")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text("axe remote")
                    .font(.body.monospaced().weight(.semibold))
                    .textSelection(.enabled)
                Text(MirrorPlatform.current.vpn != nil ? "Then tap Mirror beside this Mac. Developer VPN is a separate option for Xcode." : "Then tap the Mac in the list.")
                    .multilineTextAlignment(.center)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Button {
                dismiss()
            } label: {
                Text("Done").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 8)
        }
        .padding(24)
        .frame(maxWidth: 520)
    }

    private func submit(_ text: String) {
        guard stage != .working else { return }
        typing = false
        stage = .working
        pairing = Task {
            switch await model.pair(code: text) {
            case .failure(.cancelled):
                break
            case .success(let host):
                stage = .paired(host)
            case .failure(.badCode):
                stage = .failed("That is not a pairing code. Scan the QR code your Mac shows, or type its ten characters.")
            case .failure(.notFound):
                stage = .failed("No Mac is showing that code, or it could not be reached. Codes last ten minutes; get a new one on your Mac and check both devices are online.")
            case .failure(.refused), .failure(.badReply):
                stage = .failed("Your Mac did not accept the code. It may have been used already; get a new one on your Mac.")
            }
        }
    }

    public init(model: MirrorModel) {
        self.model = model
    }
}
