import AppKit
import CoreImage.CIFilterBuiltins
import Observation
import RemoteCore
import SwiftUI

/// One go at pairing: a code from `axe remote pair`, shown until a device uses it.
@MainActor @Observable
final class Pairing {
    enum Phase: Equatable {
        case starting
        case code(code: String, link: String)
        case paired(name: String)
        case failed(String)
    }

    private(set) var phase = Phase.starting
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ controller: RemoteController) {
        task?.cancel()
        phase = .starting
        task = Task { [weak self] in
            // A code lasts ten minutes. When one runs out, ask for the next, a few times over.
            for _ in 0..<6 {
                do {
                    for try await event in controller.pair() {
                        guard let self, !Task.isCancelled else { return }
                        switch event {
                        case .code(let code, let link, _): self.phase = .code(code: code, link: link)
                        case .paired(let name):
                            self.phase = .paired(name: name)
                            await controller.refreshDevices()
                            await controller.refreshSetup()
                            return
                        }
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.phase = .failed((error as? AxeProblem)?.errorDescription ?? error.localizedDescription)
                    return
                }
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .seconds(1))
            }
            self?.phase = .failed("No device used the code.")
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

/// The code to scan or type, and what became of it.
struct PairingPanel: View {
    @Environment(AppModel.self) private var model
    @State private var pairing = Pairing()
    /// Told when a device has paired.
    var onPaired: (String) -> Void = { _ in }
    /// The code is for a device that is waiting to type it: it is shown large, with nothing to scan.
    var typedOnly = false

    var body: some View {
        VStack(spacing: 12) {
            if typedOnly {
                large
                    .frame(width: 330, height: 76)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
            } else {
                code
                    .frame(width: 176, height: 176)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
                Text(typed)
                    .font(.system(size: 22, weight: .bold, design: .rounded).monospaced())
                    .kerning(2)
                    .textSelection(.enabled)
                    .opacity(typed.isEmpty ? 0 : 1)
                    .frame(height: 28)
                    .accessibilityLabel("Pairing code \(typed)")
            }
            status
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(height: 20)
        }
        .onAppear { pairing.start(model.controller) }
        .onDisappear { pairing.stop() }
        .onChange(of: pairing.phase) { _, phase in
            if case .paired(let name) = phase { onPaired(name) }
            if case .code(_, let link) = phase { model.pairCode = link } else { model.pairCode = nil }
        }
    }

    private var typed: String {
        if case .code(let code, _) = pairing.phase { return code }
        return ""
    }

    /// The code alone, in two halves, as large as the window allows.
    @ViewBuilder private var large: some View {
        switch pairing.phase {
        case .starting:
            ProgressView().controlSize(.small)
        case .code(let code, _):
            let half = code.index(code.startIndex, offsetBy: code.count / 2)
            HStack(spacing: 18) {
                Text(code[..<half])
                Text(code[half...])
            }
            .font(.system(size: 32, weight: .bold, design: .monospaced))
            .textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Pairing code \(code)")
        case .paired:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(Color(nsColor: .systemGreen))
        case .failed:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30))
                .foregroundStyle(Color(nsColor: .systemOrange))
        }
    }

    @ViewBuilder private var code: some View {
        switch pairing.phase {
        case .starting:
            ProgressView().controlSize(.small)
        case .code(_, let link):
            if let image = Self.qr(link) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .padding(12)
                    .accessibilityLabel("Pairing code to scan with AXe Mirror")
            }
        case .paired:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(Color(nsColor: .systemGreen))
                .transition(.scale.combined(with: .opacity))
        case .failed:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 40))
                .foregroundStyle(Color(nsColor: .systemOrange))
        }
    }

    @ViewBuilder private var status: some View {
        switch pairing.phase {
        case .starting:
            Text("Getting a code")
        case .code:
            HStack(spacing: 7) {
                ProgressView().controlSize(.mini)
                Text(typedOnly ? "Waiting for the code" : "Waiting for your iPhone")
            }
        case .paired(let name):
            Text("\(name) is paired.").foregroundStyle(.primary)
        case .failed(let reason):
            HStack(spacing: 8) {
                Text(reason).lineLimit(1)
                Button("Try Again") { pairing.start(model.controller) }.controlSize(.small)
            }
        }
    }

    static func qr(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        // Enlarged without smoothing, so every module of the code keeps a hard edge at any size.
        guard let output = filter.outputImage?.samplingNearest().transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

/// A code to scan, on the white it needs in Dark Mode too.
struct QRCode: View {
    let text: String
    let label: String

    var body: some View {
        Group {
            if let image = PairingPanel.qr(text) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .padding(12)
                    .accessibilityLabel(label)
            }
        }
        .frame(width: 176, height: 176)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
    }
}

/// Pair a Device, from the menu or Settings.
struct PairWindowView: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    @State private var paired = false

    var body: some View {
        // A device on this network found this Mac and asked for a code (see `MirrorNearby`).
        let asking = model.asking?.name
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                if asking != nil {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 30))
                        .foregroundStyle(Color.accentColor)
                        .padding(.bottom, 4)
                        .accessibilityHidden(true)
                }
                Text(asking.map { "\($0) wants to pair" } ?? "Pair a device")
                    .font(.system(size: 20, weight: .bold))
                    .multilineTextAlignment(.center)
                Text(asking.map { "It found this Mac on your network. To let it in, type this code on \($0)." }
                     ?? "Open AXe Mirror on your iPhone or iPad and scan this code, or type it in. On another Mac, choose Connect to Another Mac… in AXe.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 22)
            .padding(.horizontal, 30)
            PairingPanel(onPaired: { _ in paired = true }, typedOnly: asking != nil)
                .padding(.top, 18)
            if asking != nil, !paired {
                Text("Nothing is paired until the code is typed. It works once, for ten minutes.\nNot you? Close this window and nothing happens.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 30)
                    .padding(.top, 4)
            }
            HStack {
                Spacer()
                Button(paired ? "Done" : "Cancel", action: close)
                    .keyboardShortcut(paired ? .defaultAction : .cancelAction)
            }
            .padding(16)
        }
        .frame(width: 400)
    }
}

/// What the bridge needs, each line ticked as it is found to be so.
struct BridgeChecklist: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let setup = model.controller.setup
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "iphone")
                    .font(.system(size: 20))
                    .frame(width: 26)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(setup?.phone?.name ?? "No iPhone yet")
                        .font(.system(size: 13, weight: .semibold))
                    Text(setup?.summary ?? "Checking")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let setup, setup.paired.filter({ $0.bridgeID != nil }).count > 1 {
                    Picker("iPhone", selection: Binding(get: { setup.phone?.id ?? "" }, set: { id in
                        Task { await model.controller.refreshSetup(BridgeChoice(viewer: id)) }
                    })) {
                        ForEach(setup.paired.filter { $0.bridgeID != nil }) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            .padding(.bottom, 10)
            Divider()
            // The list is axe's own, the one `axe remote service setup` prints.
            VStack(alignment: .leading, spacing: 11) {
                ForEach(setup?.steps ?? [], id: \.text) { step($0.text, done: $0.done) }
            }
            .padding(.top, 12)
            if let problem = setup?.problem {
                Text(problem.message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .task {
            // Look again every few seconds while the list is on screen; looking for the iPhone on Wi-Fi takes longer.
            while !Task.isCancelled {
                let found = await model.controller.refreshSetup()
                if found?.problem?.clearedByLooking == true { await model.controller.refreshSetup(capture: true) }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func step(_ text: String, done: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 17))
                .foregroundStyle(done ? Color(nsColor: .systemGreen) : Color(nsColor: .tertiaryLabelColor))
                .contentTransition(.symbolEffect(.replace))
            Text(text)
                .font(.system(size: 13))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityValue(done ? "Done" : "Not yet")
    }
}

/// Set Up Wireless Bridge, from the menu.
struct BridgeWindowView: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void

    var body: some View {
        let ready = model.controller.setup.map { $0.problem == nil } ?? false
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text("Set up the bridge")
                    .font(.system(size: 20, weight: .bold))
                Text("Keep your iPhone unlocked and on this Wi‑Fi for a moment. AXe finds the rest.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 22)
            .padding(.horizontal, 30)
            BridgeChecklist()
                .padding(.horizontal, 24)
                .padding(.top, 18)
            HStack {
                if model.controller.setup?.phone == nil {
                    Button("Pair a Device…") { model.windows?.show(.pair) }
                }
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
                Button("Turn On") {
                    model.controller.set(.bridge, on: true)
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!ready)
            }
            .padding(16)
        }
        .frame(width: 460)
    }
}
