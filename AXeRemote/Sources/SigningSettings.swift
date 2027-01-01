import AppKit
import MirrorCore
import MirrorProtocol
import RemoteCore
import SigningFeature
import SwiftUI
import UniformTypeIdentifiers

/// The key a cloud agent's Mac signs builds with: made by signing in to Apple or added by hand,
/// kept in the Keychain by `axe`, and packed for an agent when one needs it. Keeping and packing
/// are `axe signing`'s doing; making and revoking are done on Apple's site (`AppleKeySheet`).
struct SigningSettings: View {
    @Environment(AppModel.self) private var model
    @State private var file: URL?
    @State private var keyID = ""
    @State private var issuerID = ""
    @State private var dropping = false
    @State private var removing = false
    @State private var byHand = false
    /// What Apple is being signed in to for: a key to make, or this one to revoke.
    @State private var apple: AppleKeyJob?

    private static let appStoreConnect = URL(string: "https://appstoreconnect.apple.com/access/integrations/api")!

    var body: some View {
        let signing = model.signing
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Let a cloud agent sign builds for your devices")
                    .font(.system(size: 13, weight: .semibold))
                Footnote("A Mac in the cloud has none of your certificates. Sign in to Apple once and AXe makes an App Store Connect key for it. A Mac you connect to asks for it when it needs to sign; for any other, hand your agent the payload.")
            }
            if let status = signing.status {
                if let key = status.kept { kept(key, signing) } else { adding(signing) }
            } else {
                card {
                    Text(signing.notice == nil ? "Looking for your key" : "Your key could not be read.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
            }
            if let notice = signing.notice { Footnote(notice) }
        }
        .task { await signing.refresh() }
        .sheet(item: $apple) { job in
            AppleKeySheet(job: job) { outcome in
                apple = nil
                Task {
                    switch outcome {
                    case .made(let key, _): await keep(key, signing)
                    case .revoked: await signing.remove()
                    }
                }
            }
        }
    }

    /// Hands a key Apple has just made to `axe`, which takes one as a file: the file is this
    /// account's alone and is gone again as soon as `axe` has the key in the Keychain.
    private func keep(_ key: MirrorSigningKey, _ signing: SigningController) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("axe-key-\(UUID().uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent("AuthKey_\(key.keyID).p8")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: file.path, contents: Data(key.privateKey.utf8), attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            signing.notice = "Apple made key \(MirrorSigningKey.short(key.keyID)), but it could not be kept on this Mac. Revoke it in App Store Connect and try again."
            return
        }
        if await !signing.add(file: file, issuerID: key.issuerID, keyID: key.keyID) {
            signing.notice = "Apple made key \(MirrorSigningKey.short(key.keyID)), but axe could not keep it. Revoke it in App Store Connect and try again."
        }
    }

    // MARK: With a key

    private func kept(_ key: SigningStatus.Key, _ signing: SigningController) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            card {
                HStack(spacing: 12) {
                    Image(systemName: "key.horizontal.fill")
                        .font(.system(size: 18))
                        .frame(width: 28)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Key \(key.shown)").font(.system(size: 13, weight: .semibold))
                        Text(([key.place.map { "In \($0)" }] + [key.added.map { "added \($0.formatted(.dateTime.day().month(.wide)))" }])
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Revoke…") { removing = true }
                        .controlSize(.small)
                        .disabled(signing.busy)
                        .accessibilityLabel("Revoke the signing key")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Button("Create Agent Payload…") { createPayload(signing) }
                        .buttonStyle(.borderedProminent)
                    Button("Copy as Secret") { copySecret(signing) }
                }
                .disabled(signing.busy)
                Footnote("Attach the payload to your agent's chat with the message it copies. For a saved cloud environment, store the secret as AXE_SIGNING_PAYLOAD.")
            }
            Footnote("Anyone with either can sign as your team. Revoke the key when the agent is finished.")
            if !model.viewer.hosts.isEmpty { macs(model.viewer) }
        }
        // Revoking needs a sign-in, and whoever cannot sign in can still have AXe forget the key.
        .confirmationDialog("Revoke this key?", isPresented: $removing) {
            Button("Revoke", role: .destructive) { apple = .revoke(keyID: key.keyID, issuerID: key.issuerID) }
            Button("Remove From AXe Only") { Task { await signing.remove() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Revoking stops it working everywhere, and every payload made from it. You sign in to Apple to do it.")
        }
    }

    /// The Macs this one connects to. One that is paired needs no payload: it asks for the key
    /// in its window, and is given it there. Here is which have it, and which need not ask.
    private func macs(_ viewer: MirrorModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Macs you connect to")
                .font(.system(size: 13, weight: .semibold))
            card {
                VStack(spacing: 0) {
                    ForEach(Array(viewer.hosts.enumerated()), id: \.element.id) { index, host in
                        if index > 0 { Divider().padding(.leading, 14) }
                        let standing = viewer.signingStanding(for: host.id)
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(host.name).font(.system(size: 13))
                                Text(Self.words(for: host, standing, in: viewer))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !standing.isUnavailable {
                                Toggle("Allow without asking", isOn: Binding(
                                    get: { viewer.signsUnasked(host) }, set: { viewer.setSignsUnasked($0, for: host.id) }))
                                    .toggleStyle(.checkbox)
                                    .font(.system(size: 12))
                                Toggle("\(host.name) signs with this key", isOn: Binding(
                                    get: { viewer.signs(host) }, set: { viewer.setSigns($0, for: host.id) }))
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .labelsHidden()
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                }
            }
            Footnote("A paired Mac asks in its window before it is given the key. Turn its switch off to take the key back the next time you connect to it.")
        }
    }

    /// How signing stands with a Mac, connected or not.
    private static func words(for host: PairedHost, _ standing: SigningStanding, in viewer: MirrorModel) -> String {
        if standing.isUnavailable || standing == .asking { return standing.words }
        guard viewer.signs(host) else { return "Asks when it needs the key" }
        // Not connected, it has said nothing: go by what it was last sent.
        guard viewer.signing[host.id] != nil else {
            return host.sentKeyID == viewer.signingKey?.keyID ? "Has the key" : "Sent the key when you next connect"
        }
        return standing.words
    }

    private func createPayload(_ signing: SigningController) {
        let panel = NSSavePanel()
        panel.title = "Create Agent Payload"
        panel.prompt = "Create"
        panel.nameFieldStringValue = "axe-signing.zip"
        panel.allowedContentTypes = [.zip]
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            guard let made = await signing.makePayload(to: url) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(made.message, forType: .string)
            // The file in Finder is the answer: nothing more is said on this screen.
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: made.path)])
        }
    }

    /// The clipboard is the answer here. It is marked so that clipboard histories leave it out.
    private func copySecret(_ signing: SigningController) {
        Task {
            guard let made = await signing.makeSecret() else { return }
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(made.value, forType: .string)
            board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        }
    }

    // MARK: Without one

    private func adding(_ signing: SigningController) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Button("Sign In to Apple…") { apple = .make(name: Self.keyName) }
                    .buttonStyle(.borderedProminent)
                    .disabled(signing.busy)
                Text("Apple makes the key. AXe keeps it in your Keychain.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            DisclosureGroup("Add a key by hand", isExpanded: $byHand) {
                byHandFields(signing).padding(.top, 10)
            }
            .font(.system(size: 13))
        }
    }

    /// What Apple lists the key as: which Mac it was made on.
    private static var keyName: String {
        let name = Host.current().localizedName ?? "this Mac"
        return String("AXe on \(name)".prefix(50))
    }

    private func byHandFields(_ signing: SigningController) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: file == nil ? "key.horizontal" : "doc.fill")
                    .font(.system(size: 18))
                    .frame(width: 28)
                    .foregroundStyle(.secondary)
                Text(file?.lastPathComponent ?? "Drop your AuthKey .p8 file here")
                    .font(.system(size: 13))
                    .foregroundStyle(file == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Choose File…", action: choose)
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(dropping ? Color.accentColor : Color(nsColor: .separatorColor),
                              style: StrokeStyle(lineWidth: dropping ? 1.5 : 1, dash: [5, 4])))
            .dropDestination(for: URL.self) { urls, _ in
                guard let dropped = urls.first(where: { $0.pathExtension.lowercased() == "p8" }) else { return false }
                file = dropped
                return true
            } isTargeted: { dropping = $0 }

            // Two fields of one width under their labels' column, and the button under the fields.
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 10) {
                GridRow {
                    Text("Issuer ID:").gridColumnAlignment(.trailing)
                    TextField("Issuer ID", text: $issuerID, prompt: Text("Shown above your team keys"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Key ID:")
                    TextField("Key ID", text: $keyID, prompt: Text("Read from the file's name"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    HStack(spacing: 12) {
                        Button("Add Key") { add(signing) }
                            .buttonStyle(.borderedProminent)
                            .disabled(file == nil || issuerID.trimmingCharacters(in: .whitespaces).isEmpty || signing.busy)
                        Link("Get a key in App Store Connect", destination: Self.appStoreConnect)
                            .font(.system(size: 12))
                            .fixedSize()
                    }
                    .padding(.top, 4)
                }
            }
            .font(.system(size: 13))
        }
    }

    private func add(_ signing: SigningController) {
        guard let file else { return }
        Task {
            guard await signing.add(file: file, issuerID: issuerID, keyID: keyID) else { return }
            self.file = nil
            keyID = ""
            issuerID = ""
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose your App Store Connect key"
        panel.prompt = "Choose"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "p8")].compactMap { $0 }
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url { file = url }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}
