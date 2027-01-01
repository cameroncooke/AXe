import MirrorCore
import MirrorProtocol
import MirrorUI
import SwiftUI
import UniformTypeIdentifiers

// Signing: this device keeps its owner's App Store Connect key and hands it to the Macs it is
// paired with, so a Mac with no Apple account of its own, a cloud agent's, can sign builds for
// this device (`MirrorSigning.swift`).
//
// A Mac is never given the key unasked. Whoever builds on it asks (`axe signing request`), and
// this device's owner is shown who is asking and allows it or not (`asksToSign`), unless they
// have said that Mac need not ask.
//
// There are two screens, and what is on each follows from where it is reached. A Mac's screen
// has a Signing section that is about that Mac and nothing else: whether it signs, and whether
// it has to ask. What is true of every Mac (the key, which Macs use it) is on a screen reached
// from the app's Settings, outside any one Mac.

/// Signing as a Mac's screen shows it, beside Simulators and Apps (`HubDoor`).
@MainActor
public enum SigningDoor {
    /// The Signing section of a Mac's screen, or nothing for a Mac whose AXe has no Signing
    /// (`MirrorModel.offersSigning`).
    public static func doors(model: MirrorModel, hostID: String) -> [HubDoor] {
        model.offersSigning(for: hostID) ? [make(model: model, hostID: hostID)] : []
    }

    public static func make(model: MirrorModel, hostID: String) -> HubDoor {
        HubDoor(title: "Signing", icon: SigningSymbol.name, tint: .indigo) {
            AnyView(SigningStatus(standing: model.signingStanding(for: hostID)))
        } content: {
            AnyView(MacSigning(model: model, hostID: hostID))
        }
    }
}

public enum SigningSymbol {
    public static let name = "checkmark.seal.fill"
}

extension View {
    /// Asks this device's owner whether the Mac that is connected may have their signing key,
    /// when someone building on that Mac asks for it. Put on the screen that has the Mac's
    /// connection: the question is only ever about the Mac in front.
    @MainActor
    public func asksToSign(model: MirrorModel, hostID: String) -> some View {
        modifier(SigningQuestion(model: model, hostID: hostID))
    }
}

/// The question, as the system's own alert on each platform.
private struct SigningQuestion: ViewModifier {
    let model: MirrorModel
    let hostID: String
    /// The request that found no key here, once its owner has been told to add one.
    @State private var toldNoKey: String?

    func body(content: Content) -> some View {
        let name = model.hosts.first { $0.id == hostID }?.name ?? "This Mac"
        let request = model.signingRequests[hostID]
        let hasKey = model.signingKey != nil
        content
            .alert("Let \(name) sign builds?", isPresented: Binding(get: { request != nil && hasKey }, set: { _ in })) {
                Button("Allow") { model.answerSigningRequest(true, for: hostID) }
                    .keyboardShortcut(.defaultAction)
                Button("Not Now", role: .cancel) { model.answerSigningRequest(false, for: hostID) }
            } message: {
                Text(Self.message(for: request, device: MirrorPlatform.current.deviceWord))
            }
            .alert("\(name) wants to sign builds", isPresented: Binding(
                get: { request != nil && !hasKey && toldNoKey != request?.id }, set: { _ in })) {
                Button("OK") { toldNoKey = request?.id }
            } message: {
                Text("It needs a signing key, and there is none here yet. Add one \(MirrorPlatform.current.signingPlace), and you are asked again.")
            }
            // Whoever is looking elsewhere is told that a question waits.
            .onChange(of: request?.id) { _, id in
                guard id != nil else { return }
                MirrorPlatform.current.notify("\(name) wants to sign a build", "Open \(MirrorPlatform.current.product.title) to allow it.")
            }
    }

    /// What allowing means, then what the key is wanted for, in the words of whoever asked.
    static func message(for request: MirrorSigningRequest?, device: String) -> String {
        let means = "It is given your signing key, and keeps it until you take it back."
        guard let note = request?.note else { return means }
        return "\(means)\n\nIt says: “\(note)”"
    }
}

/// How signing stands with a Mac, in a few words for its row.
private struct SigningStatus: View {
    let standing: SigningStanding

    var body: some View {
        switch standing {
        case .ready: Text(standing.words).foregroundStyle(.green)
        case .unavailable, .failed, .asking: Text(standing.words).foregroundStyle(.orange)
        default: Text(standing.words)
        }
    }
}

/// A Mac's Signing section: whether this Mac signs. The key itself is not this Mac's, so its row
/// here opens the screen that is about all of them.
private struct MacSigning: View {
    let model: MirrorModel
    let hostID: String
    @State private var adding = false
    @State private var signingIn = false
    @State private var showsKey = false

    var body: some View {
        if let host = model.hosts.first(where: { $0.id == hostID }) {
            content(host)
                .sheet(isPresented: $adding) { AddSigningKey(model: model) }
                .makesSigningKey(for: model, isPresented: $signingIn)
                .sheet(isPresented: $showsKey) {
                    NavigationStack {
                        SigningSettings(model: model)
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsKey = false } } }
                    }
                }
        }
    }

    @ViewBuilder
    private func content(_ host: PairedHost) -> some View {
        let standing = model.signingStanding(for: hostID)
        switch standing {
        case .unavailable(let gap):
            SigningPage { _ in
                SigningHero(scene: .trouble, title: "\(host.name) cannot sign yet", text: gap.textAndFix)
            }
            .accessibilityIdentifier("signing.unavailable")
        case .noKey, .macHasOwn:
            SigningIntro(text: "Sign in to Apple so \(host.name) can sign apps for this \(MirrorPlatform.current.deviceWord).",
                         note: {
                             if case .macHasOwn(let keyID) = standing { return "\(host.name) already has key \(MirrorSigningKey.short(keyID)), added there." }
                             return model.signingRequests[hostID] == nil ? nil : "\(host.name) is asking to sign a build now."
                         }(),
                         signIn: { signingIn = true }) {
                adding = true
            }
        case .off, .asking, .settingUp, .ready, .failed:
            Form {
                Section {
                    heading(host, standing)
                        .frame(maxWidth: .infinity)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                Section {
                    Toggle("Sign builds for this \(MirrorPlatform.current.deviceWord)", isOn: Binding(
                        get: { model.signs(host) }, set: { model.setSigns($0, for: hostID) }))
                        .accessibilityIdentifier("signing.mac.on")
                    Toggle("Allow Without Asking", isOn: Binding(
                        get: { model.signsUnasked(host) }, set: { model.setSignsUnasked($0, for: hostID) }))
                        .accessibilityIdentifier("signing.mac.unasked")
                } footer: {
                    if case .failed(let why) = standing {
                        Text("\(host.name) did not keep the key. \(why)").foregroundStyle(.orange)
                    } else {
                        Text(model.signsUnasked(host) ? "\(host.name) is given your key whenever it asks."
                                                      : "\(host.name) asks you each time it needs your key.")
                    }
                }
                if let key = model.signingKey {
                    Section {
                        Button { showsKey = true } label: {
                            LabeledContent("Key") {
                                HStack(spacing: 6) {
                                    Text(MirrorSigningKey.short(key.keyID))
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("signing.mac.key")
                    }
                }
            }
        }
    }
}

extension MacSigning {
    /// How signing stands with this Mac, said large above its switch.
    private func heading(_ host: PairedHost, _ standing: SigningStanding) -> SigningHero {
        let device = MirrorPlatform.current.deviceWord
        switch standing {
        case .ready:
            return SigningHero(width: 200, title: "Ready", text: "\(host.name) can sign apps for this \(device).")
        case .settingUp:
            return SigningHero(width: 200, title: "Setting up…", text: "Sending your key to \(host.name).")
        case .failed:
            return SigningHero(scene: .trouble, width: 200, title: "Needs attention", text: "\(host.name) cannot sign apps for this \(device) yet.")
        case .asking:
            return SigningHero(scene: .signingOff, width: 200, title: "\(host.name) is asking", text: "It wants your key, to sign apps for this \(device).")
        default:
            return SigningHero(scene: .signingOff, width: 200, title: "Off",
                               text: model.signsUnasked(host) ? "\(host.name) is given your key when it needs to sign apps for this \(device)."
                                                              : "\(host.name) asks you when it needs to sign apps for this \(device).")
        }
    }
}

/// A drawing and a few words: what heads each of Signing's screens.
private struct SigningHero: View {
    var scene: Artwork.Scene = .signing
    var width: CGFloat = 240
    let title: String
    let text: String
    var note: String?

    var body: some View {
        VStack(spacing: 16) {
            Artwork(scene: scene, width: width)
            VStack(spacing: 8) {
                Text(title).font(.title2.weight(.bold))
                Text(text).font(.body).foregroundStyle(.secondary)
                if let note {
                    Text(note).font(.subheadline).foregroundStyle(.secondary).padding(.top, 4)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A screen that is a column in the middle, as the app's other first screens are: centred where
/// there is room for it, and scrolling where the screen is too short. `short` is true on a
/// screen with little height, an iPhone on its side.
private struct SigningPage<Content: View>: View {
    @ViewBuilder let content: (_ short: Bool) -> Content

    var body: some View {
        GeometryReader { proxy in
            let balance = ScreenBalance(proxy)
            ScrollView {
                VStack(spacing: balance.short ? 16 : 24) { content(balance.short) }
                    .padding(.horizontal, 24)
                    .padding(.vertical, balance.short ? 12 : 24)
                    .frame(maxWidth: 440)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    // In the middle of the screen, where the screen has bars down one side only.
                    .padding(.leading, balance.leading)
                    .padding(.trailing, balance.trailing)
            }
        }
        .background(Color.groupedBackground)
    }
}

/// With no key yet: what Signing is for, and the two ways to a key. Signing in has Apple make
/// one; adding one by hand is for whoever cannot sign in here, or would rather not.
///
/// A drawing, a few words, and buttons the width of the column.
private struct SigningIntro: View {
    let text: String
    var note: String?
    let signIn: () -> Void
    let add: () -> Void

    var body: some View {
        SigningPage { short in
            SigningHero(width: short ? 170 : 240, title: "Builds for this \(MirrorPlatform.current.deviceWord)", text: text, note: note)
            VStack(spacing: 12) {
                Button(action: signIn) {
                    Text("Sign In to Apple…").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("signing.signIn")
                Button(action: add) {
                    Text("Add a Key by Hand…").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("signing.add")
            }
            .padding(.top, 4)
            Text("You sign in on Apple’s own page, and Apple makes the key.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension View {
    /// The sheet that signs in to Apple and keeps the key it makes.
    @MainActor
    fileprivate func makesSigningKey(for model: MirrorModel, isPresented: Binding<Bool>) -> some View {
        sheet(isPresented: isPresented) {
            AppleKeySheet(job: .make(name: "AXe Mirror on \(MirrorPlatform.current.deviceWord)")) { outcome in
                if case .made(let key, let team) = outcome { try? model.addSigningKey(key, madeFor: team) }
                isPresented.wrappedValue = false
            }
        }
    }
}

/// Signing for all of this device's Macs: the key, which Macs sign with it, and what a Mac
/// paired from now on gets. Reached from the app's Settings.
public struct SigningSettings: View {
    public let model: MirrorModel
    @State private var adding = false
    @State private var signingIn = false
    @State private var removing = false
    @State private var revoking: AppleKeyJob?

    /// Where App Store Connect lists a team's API keys and makes new ones.
    static let keysPage = URL(string: "https://appstoreconnect.apple.com/access/integrations/api")!

    public init(model: MirrorModel) { self.model = model }

    public var body: some View {
        Group {
            if let key = model.signingKey {
                Form {
                    Section {
                        HStack(spacing: 14) {
                            Image(systemName: SigningSymbol.name)
                                .font(.title2)
                                .foregroundStyle(.white)
                                .frame(width: 50, height: 50)
                                .background(Color.indigo.gradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Key \(MirrorSigningKey.short(key.keyID))").font(.headline)
                                Text(Self.added(key)).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("signing.key")
                    }
                    if !model.hosts.isEmpty {
                        Section {
                            ForEach(model.hosts) { host in
                                if case .unavailable(let gap) = model.signingStanding(for: host.id) {
                                    // Under the name, where a long Mac name leaves it room.
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(host.name)
                                        Text(gap.short).font(.footnote).foregroundStyle(.secondary)
                                    }
                                    .accessibilityElement(children: .combine)
                                } else {
                                    Toggle(host.name, isOn: Binding(get: { model.signs(host) }, set: { model.setSigns($0, for: host.id) }))
                                }
                            }
                        } header: {
                            Text("Signs builds on")
                        } footer: {
                            Text("A Mac asks you before it is given the key.")
                        }
                    }
                    Section {
                        // Revoking needs a sign-in, and whoever cannot sign in can still stop keeping the key.
                        Button("Revoke Key…", role: .destructive) { removing = true }
                            .accessibilityIdentifier("signing.revoke")
                            .confirmationDialog("Revoke this key?", isPresented: $removing, titleVisibility: .visible) {
                                Button("Revoke", role: .destructive) {
                                    if let key = model.signingKey { revoking = .revoke(keyID: key.keyID, issuerID: key.issuerID) }
                                }
                                Button("Remove From This \(MirrorPlatform.current.deviceWord) Only") { model.removeSigningKey() }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("Revoking stops it working everywhere it was sent. You sign in to Apple to do it.")
                            }
                    }
                }
                .screenColumn()
            } else {
                SigningIntro(text: "Sign in to Apple so your Macs can sign apps for this \(MirrorPlatform.current.deviceWord).",
                             signIn: { signingIn = true }) {
                    adding = true
                }
            }
        }
        .navigationTitle("Signing")
        .inlineTitle()
        .sheet(isPresented: $adding) { AddSigningKey(model: model) }
        .makesSigningKey(for: model, isPresented: $signingIn)
        .sheet(item: $revoking) { job in
            AppleKeySheet(job: job) { outcome in
                if case .revoked = outcome { model.removeSigningKey() }
                revoking = nil
            }
        }
    }

    /// "Made by AXe today · Team" for a key made by signing in here, "Added today" for one added by hand.
    static func added(_ key: MirrorModel.SigningKeySummary) -> String {
        let when = Calendar.current.isDateInToday(key.added) ? "today" : key.added.formatted(date: .abbreviated, time: .omitted)
        guard let team = key.madeFor else { return "Added \(when)" }
        return "Made by AXe \(when) · \(team)"
    }
}

extension SigningStanding {
    public var isUnavailable: Bool {
        if case .unavailable = self { true } else { false }
    }
}

/// Adds the key: the `.p8` file App Store Connect lets its owner download once, the key's ID,
/// which the file's name carries, and the team's issuer ID, copied from the same page.
struct AddSigningKey: View {
    let model: MirrorModel
    @Environment(\.dismiss) private var dismiss
    @State private var fileName: String?
    @State private var privateKey: String?
    @State private var keyID = ""
    @State private var issuerID = ""
    @State private var problem: String?
    @State private var picking = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { picking = true } label: {
                        LabeledContent("Key file") {
                            HStack(spacing: 6) {
                                Text(fileName ?? "Choose…").lineLimit(1).truncationMode(.middle)
                                if privateKey != nil { Image(systemName: "checkmark").foregroundStyle(.green) }
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("signing.file")
                    LabeledContent("Key ID") {
                        TextField("From the file’s name", text: $keyID)
                            .multilineTextAlignment(.trailing)
                            .plainEntry()
                            .accessibilityIdentifier("signing.keyID")
                    }
                    LabeledContent("Issuer ID") {
                        HStack(spacing: 8) {
                            TextField("Above your team keys", text: $issuerID)
                                .multilineTextAlignment(.trailing)
                                .plainEntry()
                                .accessibilityIdentifier("signing.issuerID")
                            PasteButton(payloadType: String.self) { issuerID = $0.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? issuerID }
                                .labelStyle(.iconOnly)
                                .buttonBorderShape(.capsule)
                        }
                    }
                } footer: {
                    if let problem { Text(problem).foregroundStyle(.red).accessibilityIdentifier("signing.problem") }
                }
                Section {
                    Button(action: add) { Text("Add Key").font(.headline).frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(privateKey == nil || keyID.isEmpty || issuerID.isEmpty)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("signing.addKey")
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button("Where to get a key") {
                    MirrorPlatform.current.open(SigningSettings.keysPage) { _ in }
                }
                .font(.footnote)
                .padding(.bottom, 8)
                .accessibilityIdentifier("signing.where")
            }
            .navigationTitle("Add a key")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            // A .p8 has no type of its own that iOS knows, so any file may be chosen and what
            // is chosen is checked.
            .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { result in
                guard case .success(let file) = result else { return }
                read(file)
            }
        }
    }

    private func read(_ file: URL) {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        do {
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= MirrorSigningKey.largestFile,
                  let text = try? String(contentsOf: file, encoding: .utf8) else {
                throw MirrorSigningProblem("\(file.lastPathComponent) is not an App Store Connect key. Use the AuthKey .p8 file downloaded from App Store Connect.")
            }
            privateKey = try MirrorSigningKey.checked(privateKey: text)
            fileName = file.lastPathComponent
            if let id = MirrorSigningKey.keyID(fromFileNamed: file.lastPathComponent) { keyID = id }
            problem = nil
        } catch {
            privateKey = nil
            fileName = nil
            problem = error.localizedDescription
        }
    }

    private func add() {
        guard let privateKey else { return }
        do {
            try model.addSigningKey(MirrorSigningKey(keyID: keyID, issuerID: issuerID, privateKey: privateKey))
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}

extension AppleKeyJob: Identifiable {
    public var id: String {
        switch self {
        case .make(let name): "make \(name)"
        case .revoke(let keyID, _): "revoke \(keyID)"
        }
    }
}
