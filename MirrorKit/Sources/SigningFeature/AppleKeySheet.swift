import MirrorCore
import MirrorProtocol
import MirrorUI
import SwiftUI
import WebKit

// Signing in to Apple to make a key, or to revoke one (`AppleKeys`).
//
// The page is Apple's own, in a web view that keeps nothing: the password and the code go to
// Apple and are never read here, and when the sheet closes the sign-in is gone with it. What
// stays is the key that was made. The same sheet is used by AXe Mirror and by AXe for Mac.

/// What the sheet is opened to do.
public enum AppleKeyJob: Equatable, Sendable {
    /// Make a key of this name.
    case make(name: String)
    /// Switch this key off at Apple.
    case revoke(keyID: String, issuerID: String)
}

public enum AppleKeyOutcome: Sendable {
    /// The key, and the name of the team it was made for.
    case made(MirrorSigningKey, team: String)
    case revoked
}

/// One sign-in and what follows it.
@MainActor @Observable
final class AppleKeyFlow: NSObject, WKNavigationDelegate, WKUIDelegate {
    enum Phase: Equatable {
        case signingIn
        case choosing([AppleTeam])
        case working(String)
        case failed(String)
    }

    private(set) var phase = Phase.signingIn
    /// Where the page is, for the bar above it.
    private(set) var place: URL?
    let web: WKWebView

    @ObservationIgnored private let job: AppleKeyJob
    @ObservationIgnored private let done: (AppleKeyOutcome) -> Void
    @ObservationIgnored private let site: URL
    @ObservationIgnored private let session: URLSession
    /// The session's cookies: the page's own, copied across once someone is signed in.
    @ObservationIgnored private let cookies: HTTPCookieStorage?
    @ObservationIgnored private var watching: NSKeyValueObservation?
    @ObservationIgnored private var waiting: Task<Void, Never>?

    init(job: AppleKeyJob, site: URL? = nil, done: @escaping (AppleKeyOutcome) -> Void) {
        self.job = job
        self.site = site ?? MirrorPlatform.current.appleSite
        self.done = done
        let setup = WKWebViewConfiguration()
        setup.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: setup)
        let ephemeral = URLSessionConfiguration.ephemeral
        cookies = ephemeral.httpCookieStorage
        session = URLSession(configuration: ephemeral)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        watching = web.observe(\.url, options: [.initial, .new]) { [weak self] web, _ in
            let url = web.url
            Task { @MainActor in self?.place = url }
        }
    }

    private var keys: AppleKeys {
        let session = session
        return AppleKeys(site: site) { request in
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, response)
        }
    }

    /// Shows Apple's sign-in page and waits for someone to be signed in.
    func start() {
        phase = .signingIn
        web.load(URLRequest(url: keys.signInPage))
        waiting?.cancel()
        waiting = Task { [weak self] in
            // A signed-in page whose site keeps answering strangely is not waited on for ever.
            var strange = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard let self, !Task.isCancelled, self.phase == .signingIn else { return }
                do {
                    if let signIn = try await self.signedIn() {
                        self.arrived(signIn)
                        return
                    }
                    strange = 0
                } catch {
                    strange += 1
                    if strange == 3 {
                        self.web.stopLoading()
                        self.phase = .failed(self.sentence(for: error))
                        return
                    }
                }
            }
        }
    }

    func stop() {
        waiting?.cancel()
        web.stopLoading()
    }

    /// Who the page has signed in, if anyone yet. Apple's site is only asked once the page
    /// holds the cookie a finished sign-in leaves, so a sign-in in progress is left alone.
    private func signedIn() async throws -> AppleSignIn? {
        let pages = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard pages.contains(where: { $0.name == "myacinfo" }) else { return nil }
        for cookie in pages { cookies?.setCookie(cookie) }
        return try await keys.signIn()
    }

    private func arrived(_ signIn: AppleSignIn) {
        web.stopLoading()
        switch job {
        case .make:
            let teams = signIn.teams.isEmpty ? [signIn.team] : signIn.teams
            if teams.count > 1 { phase = .choosing(teams) } else { make(for: signIn.team, current: signIn.team) }
        case .revoke(let keyID, let issuerID):
            revoke(keyID, issuerID: issuerID, signIn: signIn)
        }
    }

    /// The team was chosen from the list.
    func chose(_ team: AppleTeam) {
        make(for: team, current: nil)
    }

    private func make(for team: AppleTeam, current: AppleTeam?) {
        guard case .make(let name) = job else { return }
        phase = .working("Making your key")
        let keys = keys
        run {
            if current?.id != team.id { try await keys.choose(team) }
            let key = try await keys.make(named: name)
            return .made(key, team: team.name)
        }
    }

    private func revoke(_ keyID: String, issuerID: String, signIn: AppleSignIn) {
        phase = .working("Revoking your key")
        let keys = keys
        run {
            // The key's team, when Apple says which that is; otherwise each of theirs in turn.
            let others = signIn.teams.filter { $0.id != signIn.team.id }
            let order = AppleKeys.team(for: issuerID, in: signIn).map { [$0] } ?? [signIn.team] + others
            for (index, team) in order.enumerated() {
                do {
                    if index > 0 || team.id != signIn.team.id { try await keys.choose(team) }
                    try await keys.revoke(keyID: keyID)
                    return .revoked
                } catch AppleKeysProblem.noSuchKey where index < order.count - 1 {
                    continue
                }
            }
            throw AppleKeysProblem.noSuchKey
        }
    }

    private func run(_ work: @escaping @Sendable () async throws -> AppleKeyOutcome) {
        Task {
            do {
                done(try await work())
            } catch {
                phase = .failed(sentence(for: error))
            }
        }
    }

    /// What went wrong, with the way round it for the one case where trying again will not help.
    private func sentence(for error: Error) -> String {
        let told = error.localizedDescription
        guard case .changed = error as? AppleKeysProblem else { return told }
        switch job {
        case .make: return "\(told) Add a key by hand instead."
        case .revoke: return "\(told) Revoke the key in App Store Connect instead."
        }
    }

    // MARK: The page

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // The page itself goes nowhere but Apple. What Apple's pages load inside themselves is theirs to choose.
        guard action.targetFrame?.isMainFrame != false, let url = action.request.url, url.scheme != "about" else { return .allow }
        return keys.isApples(url) ? .allow : .cancel
    }

    /// A link that asks for a window of its own opens in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, keys.isApples(url) { webView.load(action.request) }
        return nil
    }
}

/// Apple's sign-in page, and then what was asked for. Closes itself by calling `done`.
public struct AppleKeySheet: View {
    private let job: AppleKeyJob
    private let done: (AppleKeyOutcome) -> Void
    /// Made when the sheet first appears: a page is costly, and this view is made anew more often than it is shown.
    @State private var flow: AppleKeyFlow?
    @Environment(\.dismiss) private var dismiss

    public init(job: AppleKeyJob, done: @escaping (AppleKeyOutcome) -> Void) {
        self.job = job
        self.done = done
    }

    public var body: some View {
        NavigationStack {
            Group { if let flow { content(flow) } }
                // Every stage fills the sheet, so the bar above it stays where it is from one to the next.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("Sign in")
                .inlineTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
        }
        .pageSheetSize()
        .onAppear {
            let flow = flow ?? AppleKeyFlow(job: job, done: done)
            self.flow = flow
            flow.start()
        }
        .onDisappear { flow?.stop() }
    }

    @ViewBuilder private func content(_ flow: AppleKeyFlow) -> some View {
        switch flow.phase {
        case .signingIn:
            VStack(spacing: 0) {
                AppleWebPlace(url: flow.place)
                // Apple's page runs to the foot of the sheet, as a page does in a browser.
                WebPage(flow.web).ignoresSafeArea(.container, edges: .bottom)
            }
            .accessibilityIdentifier("apple.signIn")
        case .choosing(let teams):
            Form {
                Section("Which team is the key for?") {
                    ForEach(teams) { team in
                        Button { flow.chose(team) } label: {
                            Text(team.name)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .rowButton()
                    }
                }
            }
            .formStyle(.grouped)
            .accessibilityIdentifier("apple.teams")
        case .working(let doing):
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text(doing).font(.headline)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("apple.working")
        case .failed(let why):
            ContentUnavailableView {
                Label("That did not work", systemImage: "exclamationmark.triangle")
            } description: {
                Text(why)
            } actions: {
                Button("Try Again") { flow.start() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            .accessibilityIdentifier("apple.failed")
        }
    }
}

/// Whose page this is, above it: the address, as a browser shows it, so that it can be checked.
private struct AppleWebPlace: View {
    let url: URL?

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                if url?.scheme == "https" { Image(systemName: "lock.fill") }
                Text(url?.host ?? " ").lineLimit(1).truncationMode(.head)
            }
            // The system gives a page inside an app passkeys only for the app's own sites, so Apple's
            // passkey button does nothing here.
            Text("Use your password. Passkeys do not work here.")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("apple.place")
    }
}
