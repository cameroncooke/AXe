import AppKit
import MirrorCore
import MirrorProtocol
import PairingFeature
import SwiftUI

/// Connect to Another Mac: the Macs on this network that can be paired with, and the code that
/// pairs. Being listed pairs nothing. Choosing a Mac asks it for a code, which appears on that
/// Mac's own screen; typing the code here is what pairs, as it is for a Mac found no other way.
/// The looking and the pairing are the shared ones (`NearbyMacs`, `MirrorModel.pair`), which the
/// iPhone app uses too.
struct ConnectView: View {
    @Environment(AppModel.self) private var model
    /// Called with the Mac that was paired, or nil when the window is closed without one.
    let done: (PairedHost?) -> Void

    private enum Stage: Equatable { case entering, working, failed(String) }

    @State private var typed = ""
    @State private var stage = Stage.entering
    @State private var pairing: Task<Void, Never>?
    @FocusState private var typing: Bool

    private var code: String? { MirrorPairingCode.normalise(typed) }
    private var nearby: NearbyMacs { model.nearby }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text("Open another Mac's simulators here")
                    .font(.system(size: 20, weight: .bold))
                Text("On the other Mac, choose Pair a Device… from the AXe menu, or run **axe remote pair**. Then type the code it shows.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 22)
            .padding(.horizontal, 34)

            nearbyList
                .padding(.horizontal, 24)
                .padding(.top, 18)

            CodeBoxes(text: $typed, focused: $typing) { connect() }
                .disabled(stage == .working)
                .padding(.top, 18)

            status
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440, minHeight: 32)
                .padding(.top, 10)

            HStack {
                Spacer()
                Button("Cancel") {
                    pairing?.cancel()
                    done(nil)
                }
                .keyboardShortcut(.cancelAction)
                Button("Connect") { connect() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(code == nil || stage == .working)
            }
            .padding(16)
        }
        .frame(width: 520)
        .onAppear {
            typing = true
            // Only while this window is open: nothing looks at the network the rest of the time.
            nearby.start(excluding: MirrorPlatform.current.deviceName())
        }
        .onDisappear {
            nearby.stop()
            pairing?.cancel()
        }
    }

    // MARK: Nearby

    @ViewBuilder private var nearbyList: some View {
        let paired = Set(model.viewer.hosts.map(\.name))
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Nearby")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                if nearby.looking == .looking, nearby.macs.isEmpty { ProgressView().controlSize(.mini) }
            }
            VStack(spacing: 0) {
                if nearby.looking == .notAllowed {
                    row(symbol: "wifi.exclamationmark", title: "AXe is not allowed to look on this network",
                        detail: "Allow it in System Settings, under Privacy & Security, Local Network. A code works either way.") {
                        Button("Open Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") { NSWorkspace.shared.open(url) }
                        }
                        .controlSize(.small)
                    }
                } else if nearby.macs.isEmpty {
                    row(symbol: "dot.radiowaves.left.and.right", title: "Looking for Macs on this network",
                        detail: "A Mac is listed while AXe Server is on. One somewhere else needs only its code.") { EmptyView() }
                }
                ForEach(nearby.macs) { mac in
                    row(symbol: "macbook", title: mac.name,
                        detail: paired.contains(mac.name) ? "Already paired. A new code pairs it afresh." : "Ask, and it shows a code on its screen.") {
                        if nearby.asking == mac.name {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Ask for a Code") { ask(mac) }
                                .controlSize(.small)
                                .disabled(stage == .working)
                                .accessibilityLabel("Ask \(mac.name) for a code")
                        }
                    }
                    if mac.id != nearby.macs.last?.id { Divider().padding(.leading, 50) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
    }

    private func row(symbol: String, title: String, detail: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 19))
                .foregroundStyle(.secondary)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func ask(_ mac: NearbyMacs.Mac) {
        Task {
            await nearby.ask(mac, as: MirrorPlatform.current.deviceName())
            if case .failed = stage { stage = .entering }
            typing = true
        }
    }

    // MARK: The code

    @ViewBuilder private var status: some View {
        switch stage {
        case .working:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking for the Mac showing that code").foregroundStyle(.secondary)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color("ToneWarn"))
        case .entering:
            if let answer = nearby.answer {
                Text(answer.note).foregroundStyle(answer.shown == nil ? AnyShapeStyle(Color("ToneWarn")) : AnyShapeStyle(.primary))
            } else {
                Text("A code works once, for ten minutes. Both Macs need to be online; they do not need to be on the same network.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func connect() {
        guard let code, stage != .working else { return }
        stage = .working
        pairing = Task {
            switch await model.viewer.pair(code: code) {
            case .success(let host): done(host)
            case .failure(.cancelled): break
            case .failure(.badCode): stage = .failed("That is not a pairing code. It has ten letters and numbers.")
            case .failure(.notFound):
                stage = .failed("No Mac is showing that code, or it could not be reached. Codes last ten minutes: ask for a new one and check both Macs are online.")
            case .failure(.refused), .failure(.badReply):
                stage = .failed("The other Mac did not accept the code. It may have been used already: ask for a new one.")
            }
            if case .failed = stage { typing = true }
        }
    }
}

/// A pairing code as ten boxes in two fives, typed or pasted. One field takes the keys; the boxes
/// show what it holds.
struct CodeBoxes: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let submit: () -> Void

    var body: some View {
        let characters = Array(text)
        ZStack {
            // The field that has the keyboard. It is there to be typed in, not looked at.
            TextField("Pairing code", text: $text)
                .textFieldStyle(.plain)
                .focused(focused)
                .onSubmit(submit)
                .opacity(0.02)
                .frame(width: 380, height: 44)
                .accessibilityIdentifier("connect.code")
                .onChange(of: text) { _, new in
                    let kept = String(new.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(MirrorPairingCode.length))
                    if kept != new { text = kept }
                }
            HStack(spacing: 6) {
                ForEach(0..<MirrorPairingCode.length, id: \.self) { index in
                    let here = index == characters.count && focused.wrappedValue
                    Text(index < characters.count ? String(characters[index]) : "")
                        .font(.system(size: 22, weight: .semibold, design: .monospaced))
                        .frame(width: 32, height: 42)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(here ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: here ? 2 : 1))
                        .padding(.trailing, index == MirrorPairingCode.length / 2 - 1 ? 10 : 0)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .onTapGesture { focused.wrappedValue = true }
    }
}
