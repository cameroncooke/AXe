import AVFoundation
import Foundation
import MirrorCore
import MirrorProtocol
import Observation

/// Owns the connection for one showing of the stream screen and republishes its state for SwiftUI.
@MainActor
@Observable
public final class StreamSession {
    public init() {}

    public private(set) var state: MirrorClient.State = .connecting
    public private(set) var stats = MirrorClient.Stats()
    public private(set) var videoSize = CGSize.zero
    public private(set) var client: MirrorClient?
    @ObservationIgnored public let surface: any StreamSurface = MirrorPlatform.current.makeSurface()
    /// The pointer the deck's trackpad moves over the picture.
    @ObservationIgnored public let pointer = SimulatorPointer()

    /// The simulator on screen, as the Mac named it when the stream started.
    public private(set) var showing: MirrorClient.Showing?
    /// True while the Mac shows no simulator and waits for one to be chosen here.
    public private(set) var choosing = false
    /// The Mac's simulators and what a new one can be made from; nil until the Mac has sent them.
    public private(set) var list: MirrorSimulatorList?
    /// The choice the Mac is working on: creating, booting or opening a simulator.
    public private(set) var progress: MirrorSimulatorProgress?
    /// What last went wrong on the Mac, said for the person holding this device, with what can be
    /// done about it from here.
    public private(set) var choiceProblem: MirrorProblem?
    /// What was last asked of the Mac, to do again when a problem offers Try Again.
    private enum Asked {
        case list, open(MirrorSimulator), create(String, MirrorDeviceType, MirrorRuntime)
        case shutDown(MirrorSimulator), delete(MirrorSimulator), restart(MirrorSimulator), restartService(MirrorSimulator)
    }
    /// The simulators restarted from here since the Mac was opened. One of them that stops
    /// answering again is offered a restart of the Mac's simulator service as well.
    public private(set) var restartedHere: Set<String> = []
    /// The simulator a restart of the Mac's simulator service has been asked for, while the app
    /// asks whether to go ahead: it shuts down every simulator on the Mac.
    public var confirmingServiceRestart: MirrorSimulator?
    @ObservationIgnored private var asked = Asked.list
    /// Whether the Mac has said anything about the choice under way; see `watchChoice`.
    @ObservationIgnored private var choiceAnswered = false
    /// Whether the next list from the Mac means it shows no simulator: see `onSimulators`.
    @ObservationIgnored private var listExpected = true
    @ObservationIgnored private var choiceWatch: Task<Void, Never>?
    /// How long the Mac may take to say it has started on a choice. It says so at once; a long
    /// boot is reported as it goes and does not count against this. The first thing the Mac does
    /// is read its list of simulators, for which it allows itself 30 seconds before it says the
    /// Mac was slow to answer: this is longer than that, so that the Mac's own word comes first.
    /// At 20 seconds the app said the Mac had not answered while the Mac was still at work.
    public static let choiceAnswerLimit = MirrorViewerRules.choiceAnswerSeconds
    /// The steps the choice under way goes through, in order: some of creating, booting, opening.
    public private(set) var plan: [String] = []
    /// Simulators the Mac is shutting down or deleting for this viewer, by UDID, with which of the two.
    public private(set) var busy: [String: String] = [:]
    /// Whether the simulator on screen is answering the Mac; nil until the Mac says otherwise.
    public private(set) var health: MirrorSimulatorHealth?
    /// How busy the Mac is; nil from a Mac that does not say.
    public private(set) var hostLoad: MirrorHostLoad?

    // MARK: Builds to install

    /// The app builds the Mac offers to install on this device, newest first.
    public private(set) var builds: [MirrorBuild] = []
    /// A build to tell the person about without their looking: one that arrived while they were
    /// connected, or a newer build of this app than the one running.
    public var announcedBuild: MirrorBuild?
    /// Why the last Install did nothing, with the build it was for. Set aside with `dismissInstallProblem`.
    public private(set) var installProblem: (build: MirrorBuild, title: String, message: String)?
    /// What is asked before a build is fetched: it is a large download, or the device will be
    /// nearly full once it is installed (`MirrorInstallRoom`). Answered with `install(_:agreed:)`,
    /// or set to nil for no.
    public struct InstallQuestion: Equatable {
        public let build: MirrorBuild
        public let title: String
        public let message: String

        public init(build: MirrorBuild, title: String, message: String) {
            self.build = build
            self.title = title
            self.message = message
        }
    }
    public var installQuestion: InstallQuestion?
    /// The build the person asked for before this device was set up to install: the setup opens,
    /// and offers it again the moment it is done.
    public var pendingInstall: MirrorBuild?
    /// The build iOS was asked to install a moment ago: said in passing (`InstallToast`), and then
    /// forgotten. iOS asks the person itself and tells this app nothing more, not that they agreed
    /// and not that they did not, so nothing here can go on saying that it is installing.
    public private(set) var installStarted: MirrorBuild?
    public static let installNoteLasts: TimeInterval = 5
    @ObservationIgnored private var buildsSeen = false
    @ObservationIgnored private var askedForBuilds = false

    /// This app's own build number, and whether a build is one of this app.
    public static let ownBuild = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    public static func isThisApp(_ build: MirrorBuild) -> Bool { build.bundleID == Bundle.main.bundleIdentifier }
    /// A build of this app that is newer than the one running.
    public static func updatesThisApp(_ build: MirrorBuild) -> Bool { isThisApp(build) && (Int(build.build) ?? 0) > ownBuild }

    // MARK: Installing from this device

    /// Whether this device can serve builds to iOS itself: the Mac's certificate has not arrived
    /// or cannot be used, it is not installed and trusted yet, or it is ready under a name.
    public enum LocalInstall: Equatable {
        case unavailable, notTrusted, ready(String)
    }
    public private(set) var localInstall = LocalInstall.unavailable
    /// Why this device's own server could not be reached, when that is not a matter of trust: the
    /// names that should lead back to this device do not, on this network. Nil while the only
    /// thing missing is the person's trust, which the steps on the setup screen are about.
    public private(set) var setupHint: String?
    /// The build being fetched from the Mac over the connection, and how far it has got.
    public private(set) var fetching: (id: String, received: Int, size: Int)?
    /// How fast it is coming, in bytes a second; nil until there is a second of it to judge by.
    public private(set) var fetchRate: Int?
    @ObservationIgnored private var fetchSamples: [(at: Double, received: Int)] = []
    /// The build iOS's installer has taken from this device, and how much of it.
    public private(set) var takenByIOS: (id: String, what: String)?
    @ObservationIgnored private var installIdentity: MirrorInstallIdentity?
    @ObservationIgnored private var installServer: LocalInstallServer?
    /// The build whose hand-over to iOS is being made ready (`hand`), so that a second tap makes no second one.
    @ObservationIgnored private var handing: String?
    /// Whether a caller of the server has gone away without asking for anything since a build was last offered to iOS.
    @ObservationIgnored private var hungUpOn = false
    /// Waits to see whether iOS comes for the build it was offered (`open`).
    @ObservationIgnored private var handWatch: Task<Void, Never>?
    @ObservationIgnored private var askedForIdentity = false
    /// Why the Mac could not make its certificate, in its words, when it could not.
    @ObservationIgnored private var identityProblem: String?
    @ObservationIgnored private var fetch: (build: MirrorBuild, host: String, file: URL, handle: FileHandle)?
    /// The fetch has no connection to go on with, and carries on when there is one: see `resumeFetch`.
    /// The build last handed to iOS, which may still be taking it from this device.
    @ObservationIgnored private var lastHanded: String?
    @ObservationIgnored private var fetchWaits = false
    @ObservationIgnored private var fetchWatch: Task<Void, Never>?
    /// How many times in a row the Mac has said it is still sending an earlier piece (`fetchFailed`).
    @ObservationIgnored private var busyAnswers = 0
    /// The build whose question (`installQuestion`) the person said yes to: Try Again does not ask it again.
    @ObservationIgnored private var agreedTo: String?
    @ObservationIgnored private var keepAwake = 0

    /// The name the authority's certificate has under Certificate Trust Settings.
    public var installAuthorityName: String { installIdentity?.authorityName ?? "AXe Mirror installs" }

    private func gotInstallIdentity(_ identity: MirrorInstallIdentity) {
        identityProblem = nil
        // The person is about to be asked to trust this authority fully. It is offered only if its
        // own certificate limits it to the names that point at this device: then nothing signed by
        // it for any other site is accepted by iOS, whoever holds its key, and that does not rest
        // on the Mac's word.
        guard MirrorCertificateLimits.isLimited(identity.authority, to: MirrorInstallIdentity.loopbackNames),
              Set(identity.names).isSubset(of: Set(MirrorInstallIdentity.loopbackNames)) else {
            identityProblem = "Its certificate is not limited to installs on this device. Update AXe on the Mac."
            installServer?.stop()
            installServer = nil
            installIdentity = nil
            localInstall = .unavailable
            return
        }
        guard identity != installIdentity || installServer == nil else { return }
        installIdentity = identity
        installServer?.stop()
        installServer = LocalInstallServer(identity: identity)
        watchInstallServer()
        localInstall = installServer == nil ? .unavailable : .notTrusted
        checkLocalInstall()
    }

    /// Finds out whether iOS trusts this device's own server yet: this app asks it over HTTPS under
    /// each name in turn, as iOS's installer will. Run when the certificate arrives and each time
    /// the app comes to the front, which is when the person returns from Settings.
    public func checkLocalInstall() {
        Task { @MainActor [weak self] in await self?.refreshLocalInstall() }
    }

    /// Has the server say what iOS's installer does with it: what it fetched, and that it hung up.
    private func watchInstallServer() {
        installServer?.onFetched = { [weak self] id, what in
            guard let self else { return }
            self.takenByIOS = (id, what)
            // iOS has the whole package, so the person has agreed to the install. When it is a
            // new copy of this app, nothing happens until this app's VPN is off.
            if what == "package", MirrorViewerRules.replacesThisApp(self.builds.first { $0.id == id }?.bundleID) {
                MirrorPlatform.current.vpn?.makeWayForUpdate()
            }
        }
        installServer?.onHungUp = { [weak self] in self?.hungUpOn = true }
    }

    /// The same, for a caller that waits for the answer: `localInstall` says it when this returns.
    private func refreshLocalInstall() async {
        guard let identity = installIdentity, let server = installServer else { return }
        // iOS may have suspended the app while the person was in Settings, and closed the
        // server with it: a new one, before asking whether it is trusted.
        if await !server.isAlive(), installServer === server {
            server.stop()
            installServer = LocalInstallServer(identity: identity)
            watchInstallServer()
        }
        guard let port = installServer?.securePort else {
            // No server could be started in the old one's place. It went on saying it was ready.
            localInstall = .unavailable
            return
        }
        var failures: [URLError.Code] = []
        for name in identity.names {
            guard let url = URL(string: "https://\(name):\(port)/healthz") else { continue }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 4)
            request.httpMethod = "GET"
            let session = URLSession(configuration: .ephemeral)
            var answered = false
            do {
                answered = (try await session.data(for: request).1 as? HTTPURLResponse)?.statusCode == 200
            } catch {
                failures.append((error as? URLError)?.code ?? .unknown)
            }
            session.finishTasksAndInvalidate()
            if answered {
                localInstall = .ready(name)
                setupHint = nil
                return
            }
        }
        if installServer != nil { localInstall = .notTrusted }
        setupHint = MirrorViewerRules.setupHint(for: failures)
    }

    /// Opens the authority's certificate in Safari, which is the only way iOS takes one. This app
    /// goes on serving it for the half minute iOS allows an app that is not in front.
    public func installAuthority() {
        guard let port = installServer?.plainPort, let url = URL(string: "http://localhost:\(port)/authority.cer") else { return }
        stayAwake()
        MirrorPlatform.current.open(url) { _ in }
    }

    private func stayAwake() {
        let platform = MirrorPlatform.current
        if keepAwake != 0 { platform.endBackgroundWork(keepAwake) }
        keepAwake = platform.beginBackgroundWork { [weak self] in
            guard let self else { return }
            MirrorPlatform.current.endBackgroundWork(self.keepAwake)
            self.keepAwake = 0
        }
    }

    /// Where this device keeps a build it has fetched, or the part of one that has arrived: in
    /// the caches folder, under the build's ID.
    private static let buildsFolder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    private static func file(for id: String) -> URL? { buildsFolder?.appendingPathComponent("build-\(id).ipa") }

    /// The room this device has, in bytes: what iOS would make for something the person asked
    /// for, which counts what it can clear out. Nil when it does not say.
    private static func freeRoom() -> Int? {
        let values = try? buildsFolder?.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let room = values?.volumeAvailableCapacityForImportantUsage, room > 0 { return Int(clamping: room) }
        return values?.volumeAvailableCapacity
    }

    /// What installing a build would take of this device's storage, with what it already holds
    /// of the build counted.
    private func room(for build: MirrorBuild) -> MirrorInstallRoom {
        let onDisk = Self.file(for: build.id).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        let held = onDisk != nil && onDisk == build.size ? onDisk ?? 0
            : MirrorViewerRules.fetchStart(onDisk: onDisk, size: build.size, hasDigest: build.sha256 != nil)
        return MirrorInstallRoom(package: build.size ?? 0, installed: build.installedSize, held: held, free: Self.freeRoom())
    }

    /// Fetches a build from the Mac over the connection, a piece at a time, then hands it to iOS
    /// from this device. A copy already fetched whole is used as it is, and a part left by a fetch
    /// that stopped is carried on from (`MirrorViewerRules.fetchStart`).
    private func fetchAndInstall(_ build: MirrorBuild, host: String) {
        guard fetch == nil, fetching == nil, let caches = Self.buildsFolder, let file = Self.file(for: build.id) else { return }
        // Whether a copy fetched before is still whole is found out off the main thread: reading
        // and hashing a large build takes seconds, and the screen stood still for them. Shown as
        // a fetch at nothing meanwhile, which also keeps a second tap from starting another.
        fetching = (build.id, 0, build.size ?? 0)
        // Only the build being installed and the one handed to iOS last are kept on the device.
        let keeping = Set([build.id, lastHanded].compactMap { $0 })
        Task.detached {
            MirrorViewerRules.tidyBuilds(keeping: keeping, in: caches)
            let onDisk = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            // Only a file of the build's own length can be the whole build, so only that is hashed.
            let kept = build.sha256.map { onDisk != nil && (build.size == nil || onDisk == build.size) && LocalInstallServer.digest(of: file) == $0 } ?? false
            let start = kept ? 0 : MirrorViewerRules.fetchStart(onDisk: onDisk, size: build.size, hasDigest: build.sha256 != nil)
            await MainActor.run { [weak self] in
                guard let self, self.fetch == nil, self.fetching?.id == build.id else { return }
                if kept {
                    self.fetching = nil
                    self.hand(build, file: file)
                } else {
                    self.startFetch(build, host: host, into: file, from: start)
                }
            }
        }
    }

    /// Opens the build's file and asks the Mac for it: from nothing, or from the end of the part
    /// an earlier fetch left (`from`), which is then added to.
    private func startFetch(_ build: MirrorBuild, host: String, into file: URL, from start: Int) {
        if start == 0 || !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: file), let end = try? handle.seekToEnd() else {
            fetching = nil
            installProblem = (build, "This device could not keep the build", "There may be no room for it.")
            return
        }
        // The file's own end is where the next piece goes, whatever was thought to be there.
        let received = Int(clamping: end)
        fetch = (build, host, file, handle)
        fetching = (build.id, received, build.size ?? 0)
        busyAnswers = 0
        // The speed is of what comes now: a part kept from before is where it starts counting.
        fetchSamples = [(ProcessInfo.processInfo.systemUptime, received)]
        fetchRate = nil
        if state == .connected {
            ask(for: build.id, from: received)
        } else {
            // Install was tapped while the connection was being made again. Asking now would be
            // asking nobody, and the build would stand at 0% for ever: it is asked for when the
            // Mac is back and has said what it offers (`resumeFetch`).
            fetchWaits = true
        }
    }

    /// A fetch that was under way when the connection went, or was asked for while there was none,
    /// carries on from where it stopped once the Mac is back and offers the same build: what has
    /// arrived is kept, and the whole file is checked at the end as ever. A Mac that no longer
    /// offers that build ends it.
    private func resumeFetch(offered: [MirrorBuild]) {
        guard fetchWaits, let fetch, let progress = fetching else { return }
        fetchWaits = false
        guard offered.contains(where: { $0.id == fetch.build.id && $0.sha256 == fetch.build.sha256 }) else {
            stopFetch(keepingPart: false)
            installProblem = (fetch.build, "The Mac no longer has that build", "It was removed while this device was fetching it.")
            return
        }
        fetchSamples = [(ProcessInfo.processInfo.systemUptime, progress.received)]
        ask(for: fetch.build.id, from: progress.received)
    }

    /// Asks the Mac for the next piece, and notices if nothing comes of it: a Mac that neither
    /// sends the piece nor says why would otherwise leave the build at the same percentage for
    /// ever, with every Install button waiting on it.
    private func ask(for id: String, from offset: Int) {
        client?.fetchBuild(id, offset: offset)
        fetchWatch?.cancel()
        fetchWatch = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.fetchStallLimit * 1_000_000_000)
            guard !Task.isCancelled, let self, let fetch = self.fetch, fetch.build.id == id, self.fetching?.received == offset,
                  !self.fetchWaits, self.state == .connected else { return }
            self.stopFetch(keepingPart: true)
            self.installProblem = (fetch.build, "The Mac stopped sending the build", "Nothing has arrived for a while. " + Self.carriesOn(from: offset, of: fetch.build))
        }
    }
    /// How long one piece may take, in seconds. A piece is 512 KiB, so this allows a link of 50 kbit/s.
    public static let fetchStallLimit: UInt64 = 90

    private func gotPiece(_ piece: MirrorBuildPiece) {
        guard let fetch, let progress = fetching, piece.id == fetch.build.id, piece.offset == progress.received else { return }
        do {
            try fetch.handle.write(contentsOf: piece.bytes)
        } catch {
            // Most often no room. Carrying on would fetch the rest of a file that cannot be kept,
            // and then call it damaged. The part goes too: it is the room that is wanted.
            stopFetch(keepingPart: false)
            installProblem = (fetch.build, "This device could not keep the build", "There may be no room for it. Free some space, then try again.")
            return
        }
        let received = progress.received + piece.bytes.count
        fetching = (progress.id, received, progress.size)
        busyAnswers = 0
        fetchSamples = MirrorViewerRules.fetchSamples(fetchSamples, adding: (ProcessInfo.processInfo.systemUptime, received))
        fetchRate = MirrorViewerRules.fetchRate(fetchSamples)
        let finished = piece.bytes.count < MirrorBuildFetch.largest || (progress.size > 0 && received >= progress.size)
        guard finished else { ask(for: piece.id, from: received); return }
        fetchWatch?.cancel()
        try? fetch.handle.close()
        self.fetch = nil
        fetching = nil
        fetchRate = nil
        let build = fetch.build, file = fetch.file
        Task.detached {
            let sound = build.sha256.map { $0 == LocalInstallServer.digest(of: file) } ?? true
            await MainActor.run { [weak self] in
                guard sound else {
                    try? FileManager.default.removeItem(at: file)
                    self?.installProblem = (build, "The build arrived damaged", "What this device received is not what the Mac published. Try again.")
                    return
                }
                self?.hand(build, file: file)
            }
        }
    }

    private func fetchFailed(_ failure: MirrorBuildFetchFailure) {
        guard let fetch, failure.id == fetch.build.id else { return }
        // The Mac takes one request at a time, and it is still sending a piece asked for before
        // this fetch began: by a fetch that was cancelled, or one that stopped. It takes the next
        // request when that piece has gone, so it is asked again, each second, for as long as one
        // piece is given to arrive.
        if failure.message == MirrorBuildFetchFailure.busy, busyAnswers < Int(Self.fetchStallLimit), let received = fetching?.received {
            busyAnswers += 1
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.fetch?.build.id == failure.id, self.fetching?.received == received, !self.fetchWaits, self.state == .connected else { return }
                self.ask(for: failure.id, from: received)
            }
            return
        }
        // What has arrived is kept while the Mac still offers the build, for Try Again to carry
        // on from. A build the Mac has removed is not coming back.
        let offered = builds.contains { $0.id == fetch.build.id && $0.sha256 == fetch.build.sha256 }
        let received = fetching?.received ?? 0
        stopFetch(keepingPart: offered)
        installProblem = (fetch.build, "The Mac could not send the build", offered && received > 0 ? failure.message + " " + Self.carriesOn(from: received, of: fetch.build) : failure.message)
    }

    /// Said under a fetch that stopped part-way: where Try Again starts from.
    private static func carriesOn(from received: Int, of build: MirrorBuild) -> String {
        guard received > 0, let size = build.size, size > 0, build.sha256 != nil else { return "Try again." }
        return "Try Again carries on from \(Int((Double(received) / Double(size) * 100).rounded(.down)))%."
    }

    /// Stops the fetch under way because the person said to: nothing is said about it, and what
    /// had arrived is removed. The Mac sends a piece only when it is asked for one, so there is
    /// nothing to tell it; a piece already on its way is dropped when it arrives (`gotPiece`).
    public func cancelFetch() {
        guard fetching != nil else { return }
        let id = fetching?.id
        if fetch != nil {
            stopFetch(keepingPart: false)
        } else {
            // The copy from before is still being looked at (`fetchAndInstall`): that ends when
            // it finds nothing is wanted any more.
            fetching = nil
        }
        if let id, id != lastHanded, let file = Self.file(for: id) { try? FileManager.default.removeItem(at: file) }
        agreedTo = nil
    }

    /// Sets the last problem aside. The part of a build a failed fetch left for Try Again goes
    /// with it: the person is not trying again.
    public func dismissInstallProblem() {
        if let id = installProblem?.build.id, id != lastHanded, fetching?.id != id, let file = Self.file(for: id) {
            try? FileManager.default.removeItem(at: file)
        }
        installProblem = nil
        agreedTo = nil
    }

    /// Hands iOS a build this device now holds: its manifest's address on this device's own server.
    /// The server is asked first whether it still answers. iOS closes it whenever it suspends the
    /// app, and a build offered from a server that has gone is a build iOS never asks about.
    private func hand(_ build: MirrorBuild, file: URL) {
        guard handing == nil else { return }
        handing = build.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshLocalInstall()
            self.handing = nil
            switch self.localInstall {
            case .ready(let host):
                guard let server = self.installServer,
                      let text = MirrorBuild.installURL(manifest: server.serve(build.id, LocalInstallServer.Served(file: file, bundleID: build.bundleID, buildNumber: build.build, title: build.name, host: host))),
                      let link = URL(string: text) else {
                    self.installProblem = (build, "This device could not offer the build to iOS", "Try again.")
                    return
                }
                self.lastHanded = build.id
                self.agreedTo = nil
                self.takenByIOS = nil
                self.hungUpOn = false
                self.stayAwake()
                self.open(build, link)
            case .notTrusted:
                // iOS has stopped trusting this device's server since the build was asked for:
                // the setup opens, and offers the build again when it is done.
                self.pendingInstall = build
            case .unavailable:
                self.installProblem = (build, "This device could not offer the build to iOS", "Its own server for builds would not start. Close AXe Mirror, open it and try again.")
            }
        }
    }

    /// Ends a fetch. What had arrived of it is removed, or kept for a later fetch of the same
    /// build to carry on from.
    private func stopFetch(keepingPart: Bool) {
        fetchWaits = false
        fetchWatch?.cancel()
        guard let fetch else { return }
        try? fetch.handle.close()
        if !keepingPart { try? FileManager.default.removeItem(at: fetch.file) }
        self.fetch = nil
        fetching = nil
        fetchRate = nil
    }

    private func received(_ list: [MirrorBuild]) {
        buildListsSeen += 1
        // Builds come over the connection: ask once for the certificate this device will serve
        // them to iOS with.
        if !askedForIdentity, !list.isEmpty, MirrorPlatform.current.installsBuilds {
            askedForIdentity = true
            client?.requestInstallIdentity()
        }
        let known = Set(builds.map(\.id))
        let arrived = list.first { !known.contains($0.id) }
        builds = list
        // A device that cannot install builds lists them, and that is all it does with them.
        guard MirrorPlatform.current.installsBuilds else { return }
        resumeFetch(offered: list)
        if buildsSeen {
            // Published while this viewer was connected: somebody means it to be installed now.
            if let arrived { announcedBuild = arrived }
        } else {
            buildsSeen = true
            announcedBuild = list.first(where: Self.updatesThisApp)
            // What an earlier run of the app left behind: a build this Mac still offers is kept,
            // whole to install again or in part to carry on from, and the rest is removed.
            let keeping = Set(list.map(\.id) + [lastHanded, fetching?.id].compactMap { $0 })
            if let folder = Self.buildsFolder {
                Task.detached(priority: .utility) { MirrorViewerRules.tidyBuilds(keeping: keeping, in: folder) }
            }
        }
        if let announced = announcedBuild, !list.contains(where: { $0.id == announced.id }) { announcedBuild = nil }
    }

    // MARK: Passing a build on to the Mac's other devices

    /// The build this device has asked the Mac to pass on, until the Mac says who was told.
    public private(set) var passingOn: String?
    /// Who the Mac told of the last build passed on from here.
    public var passedOn: MirrorBuildOfferResult?

    /// Has the Mac offer a build on its other devices: for a device that lists builds and cannot
    /// install them, as a Mac is. An older Mac does not answer, and is given up on.
    public func passOn(_ build: MirrorBuild) {
        guard state == .connected, passingOn == nil else { return }
        passedOn = nil
        passingOn = build.id
        client?.offerBuild(build.id)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, self.passingOn == build.id else { return }
            self.passingOn = nil
            // Only an older Mac says nothing at all, and what it runs says why.
            let gap = MirrorGap.find(.buildOffers, in: self.hostHello, of: "This Mac", expected: .axe)
            self.passedOn = MirrorBuildOfferResult(id: build.id, devices: [], problem: gap.map { $0.text + " Update AXe on that Mac." } ?? "The Mac did not answer.")
        }
    }

    /// Another device passed a build on to this one: it is offered as a build published just now is.
    private func offered(_ offer: MirrorBuildOffer) {
        guard MirrorPlatform.current.installsBuilds, let build = builds.first(where: { $0.id == offer.id }), !build.isExpired() else { return }
        announcedBuild = build
    }

    /// Installs a build: it is fetched from the Mac over the connection and handed to iOS from
    /// this device. Before the device is set up for that, the build is kept as the one wanted and
    /// the Builds screen opens the setup, which offers it again when it is done.
    ///
    /// Before anything is fetched the device's storage is looked at (`MirrorInstallRoom`). A build
    /// there is no room for is refused, with what it needs. A large download, or one that leaves
    /// the device nearly full, is asked about first (`installQuestion`), and `agreed` is the yes.
    /// Try Again after a fetch that failed does not ask again.
    public func install(_ build: MirrorBuild, agreed: Bool = false) {
        installProblem = nil
        handWatch?.cancel()
        installQuestion = nil
        guard !build.isExpired() else {
            installProblem = (build, "This build has expired", "Its signing profile is no longer valid. Publish it again on the Mac.")
            return
        }
        switch localInstall {
        case .ready(let host):
            pendingInstall = nil
            guard fetching == nil else { return }       // one at a time; the buttons say so
            switch room(for: build).verdict(for: "\(build.name) \(build.versionText)") {
            case .refuse(let title, let message):
                installProblem = (build, title, message)
                return
            case .ask(let title, let message) where !agreed && agreedTo != build.id:
                installQuestion = InstallQuestion(build: build, title: title, message: message)
                return
            case .ask, .install:
                break
            }
            agreedTo = agreed ? build.id : agreedTo
            if announcedBuild?.id == build.id { announcedBuild = nil }
            fetchAndInstall(build, host: host)
        case .notTrusted:
            pendingInstall = build
        case .unavailable:
            // The certificate comes within a moment of the builds; ask again in case it was lost.
            client?.requestInstallIdentity()
            if let identityProblem {
                // The Mac has said it cannot make one: waiting will not help, and it says why.
                installProblem = (build, "Your Mac could not get ready to install", identityProblem)
            } else {
                installProblem = (build, "Not ready to install yet", "This device is still waiting for the Mac’s certificate. Try again in a moment.")
            }
        }
    }

    private func open(_ build: MirrorBuild, _ link: URL) {
        client?.reportInstall(build.id)
        installStarted = build
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.installNoteLasts * 1_000_000_000))
            if self?.installStarted?.id == build.id { self?.installStarted = nil }
        }
        handWatch?.cancel()
        MirrorPlatform.current.open(link) { [weak self] opened in
            guard let self else { return }
            guard opened else {
                self.installStarted = nil
                self.installProblem = (build, "iOS did not take the build", "This device would not open the install link.")
                return
            }
            // iOS fetches the build's manifest from this device before it asks anything. When it
            // never comes for it there will be no question, and it says nothing of why: the
            // person is told, where they were left looking at a screen that had gone quiet.
            self.handWatch = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(MirrorViewerRules.handOverLimit * 1_000_000_000))
                // Only while the person is still waiting on this build: not over a fetch or a problem of another.
                guard !Task.isCancelled, let self, self.lastHanded == build.id, self.fetching == nil, self.installProblem == nil,
                      let problem = MirrorViewerRules.handOverProblem(fetched: self.takenByIOS?.id == build.id, hungUp: self.hungUpOn) else { return }
                self.installStarted = nil
                self.installProblem = (build, problem.title, problem.message)
            }
        }
    }

    /// When the simulator stopped answering; Restart is offered at once on a quiet Mac, and on a
    /// busy one only after `restartAfterOnBusyMac`, as it may yet catch up.
    public private(set) var unansweredSince: Date?
    public static let restartAfterOnBusyMac: TimeInterval = 60

    /// Why the last fold of an iPhone Duo simulator failed, in the Mac's words; shown for a while.
    public private(set) var foldProblem: String?
    @ObservationIgnored private var foldProblemTimer: Task<Void, Never>?

    // MARK: Turning the simulator

    /// For an iPad simulator: turn it to the shape the screen has room for, landscape when the room
    /// is wide and portrait when it is tall. Kept between launches. Turning it by hand stops this
    /// for that simulator until it is opened again.
    public var fitsToScreen: Bool = (UserDefaults.standard.object(forKey: "MirrorFitsToScreen") as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(fitsToScreen, forKey: "MirrorFitsToScreen")
            // Switched on, it fits the picture that is on screen now: it used to wait for the
            // room or the picture to change shape first, and until then nothing happened.
            if fitsToScreen {
                turnedByHand = nil
                lastFit = nil
                if hasPicture, !folding { fit(roomIsWide: roomIsWide) }
            }
        }
    }
    @ObservationIgnored private var turnedByHand: String?      // the simulator last turned by hand
    /// Whether the picture's room is wider than it is tall, as the layout last said.
    @ObservationIgnored public var roomIsWide = false
    @ObservationIgnored private var lastFit: (simulator: String, wide: Bool)?

    /// Which way the simulator was last asked to turn from here, for a Mac that does not say
    /// which way its picture turned.
    @ObservationIgnored public private(set) var lastTurn: String?

    public func rotate(_ to: String) {
        turnedByHand = showing?.udid
        lastTurn = to
        client?.rotate(to)
    }

    /// Turns an iPad simulator, or an iPhone Duo simulator lying flat, to the
    /// room's shape, once for each change of room or simulator, so an app that will not turn is not
    /// asked again and again. A half-open Duo is never turned: that would change tabletop into book.
    /// True when the simulator was asked to turn.
    @discardableResult
    public func fit(roomIsWide: Bool) -> Bool {
        guard fitsToScreen, !MirrorPlatform.current.roomFollowsPicture, let showing, showing.canRotate, turnedByHand != showing.udid,
              videoSize.width > 0, videoSize.height > 0 else { return false }
        let flatDuo = showing.hasHinge && screen?.role == "inner" && screen?.isBent == false
        guard showing.isIPad || flatDuo else { return false }
        let pictureIsWide = videoSize.width > videoSize.height
        guard pictureIsWide != roomIsWide else { lastFit = (showing.udid, roomIsWide); return false }
        if let lastFit, lastFit.simulator == showing.udid, lastFit.wide == roomIsWide { return false }
        lastFit = (showing.udid, roomIsWide)
        client?.rotate(roomIsWide ? MirrorRotationRequest.landscape : MirrorRotationRequest.portrait)
        return true
    }

    // MARK: The iPhone Duo

    /// Which screen of an iPhone Duo simulator the picture is, and its hinge, as the Mac last said.
    public private(set) var screen: MirrorScreenState?

    /// True while an iPhone Duo simulator is shown as a 3D device to fold. Touches then move the
    /// device, not the simulator. It goes back to the flat picture `foldReturnAfter` after the last
    /// drag, or when Done is tapped.
    public private(set) var folding = false
    @ObservationIgnored private var foldReturn: Task<Void, Never>?
    @ObservationIgnored private var dragging = false
    public static let foldReturnAfter: UInt64 = 1_500_000_000
    /// The strip at the bottom of the picture's room that the fold buttons and their line of words
    /// have; the 3D Duo keeps clear of it.
    public static let foldControlsHeight: CGFloat = 96
    /// The angle last asked of the simulator and not yet seen on it; nil once it is there. While it
    /// is set the 3D Duo stays up: going back to the picture first would show the old screen.
    public private(set) var foldWanted: Double?
    /// For a fold to open flat: the shape the inner screen was asked to have.
    @ObservationIgnored private var foldWide: Bool?
    @ObservationIgnored private var foldSent: (degrees: Double, at: Date)?
    /// How long the simulator has to get to the angle before the 3D Duo stops waiting for it. The
    /// hinge takes a third of a second (iOS 27.3 simulator, 21 November 2026), and the inner screen
    /// lights 1.2 s after it is opened; one the Mac has to shut and open again to light it takes
    /// about four seconds (22 November 2026).
    public static let foldWait: TimeInterval = 6
    @ObservationIgnored private var returning = false
    @ObservationIgnored private var modelSync: Task<Void, Never>?

    /// Which screen of an iPhone Duo simulator is lit and how far it is open, as two short words:
    /// "Inner" and "Open", "Inner" and "90°", "Outer" and "Closed". Nil for a simulator without a hinge.
    public var screenParts: (screen: String, position: String)? {
        guard let screen, showing?.hasHinge == true else { return nil }
        let name = screen.role == "outer" ? "Outer" : "Inner"
        guard let degrees = screen.degrees else { return (name, "") }
        if degrees <= 5 { return (name, "Closed") }
        if degrees >= 175 { return (name, "Open") }
        return (name, "\(Int(degrees))°")
    }

    /// The same in one line: "Inner screen · Open", "Inner screen · Half open 90°", "Outer screen · Closed".
    public var screenLine: String? {
        guard let parts = screenParts else { return nil }
        let position = parts.position.hasSuffix("°") ? "Half open \(parts.position)" : parts.position
        return position.isEmpty ? "\(parts.screen) screen" : "\(parts.screen) screen · \(position)"
    }

    private var outerLit: Bool { screen?.role == "outer" }

    /// Turns the flat picture into the 3D Duo. Its halves get the stream's frames first, so the
    /// picture on them is live from the moment they take over.
    public func beginFolding() {
        guard !folding, !surface.isFolding, hasPicture, showing?.hasHinge == true, let client, let fold = surface.fold else { return }
        folding = true
        client.mirror(to: fold.renderers)
        fold.bottomReserve = Self.foldControlsHeight
        fold.onFold = { [weak self] degrees in self?.foldTo(degrees) }
        // While a finger is still folding, the simulator's hinge follows it: one message for each
        // few degrees, which the simulator takes as it does a slider being dragged. Only where a
        // screen is in use (`DuoFold.usable`): between closed and half open the inner screen is
        // dark, and a hinge that rests there a second keeps the outer one lit when opened further.
        fold.onFolding = { [weak self] degrees in
            guard let self else { return }
            if DuoFold.usable(degrees) != degrees { return }
            if let sent = self.foldSent, abs(sent.degrees - degrees) < 4 || Date().timeIntervalSince(sent.at) < 0.08 { return }
            self.foldTo(degrees, settled: false)
        }
        fold.onDragging = { [weak self] dragging in
            guard let self else { return }
            self.dragging = dragging
            if dragging { self.foldReturn?.cancel() } else { self.scheduleFoldReturn() }
        }
        Task { @MainActor [weak self] in
            // Time for the halves to show the frame on screen now; a still screen sends no new one.
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard let self, self.folding else { return }
            self.surface.beginFolding(at: self.screen?.degrees ?? (self.outerLit ? 0 : 180), outerLit: self.outerLit)
        }
    }

    /// Lays the Duo flat again and gives way to the flat picture, which must be the simulator's
    /// screen as it now is. So a fold still on its way is waited for first: until the Mac says the
    /// simulator is there and that screen's picture has arrived, a third of a second as a rule and
    /// `foldWait` at most. Then, if the room has changed shape while the Duo was being folded, the
    /// simulator is turned to it, so that nothing turns once the picture is back: a few hundredths
    /// of a second, and `turnWait` at most.
    public func endFolding() {
        foldReturn?.cancel()
        guard folding, !returning else { return }
        guard surface.isFolding else { finishFolding(); return }
        returning = true
        Task { @MainActor [weak self] in
            while let self, self.returning, self.foldWanted != nil || !self.pictureIsOfScreen,
                  let sent = self.foldSent, Date().timeIntervalSince(sent.at) < Self.foldWait {
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            if let self, self.returning, self.fit(roomIsWide: self.roomIsWide) {
                let asked = Date()
                while self.returning, Date().timeIntervalSince(asked) < Self.turnWait, (self.videoSize.width > self.videoSize.height) != self.roomIsWide {
                    try? await Task.sleep(nanoseconds: 30_000_000)
                }
            }
            guard let self, self.returning else { return }
            self.returning = false
            self.finishFolding()
        }
    }
    public static let turnWait: TimeInterval = 0.8

    /// Stops folding at once, as when the simulator goes away.
    private func stopFolding() {
        returning = false
        finishFolding()
    }

    private func finishFolding() {
        foldReturn?.cancel()
        modelSync?.cancel()
        guard folding else { return }
        folding = false
        foldWanted = nil
        foldSent = nil
        guard surface.isFolding else { client?.mirror(to: []); return }
        surface.endFolding(outerLit: outerLit) { [weak self] in
            guard let self, !self.folding else { return }
            self.client?.mirror(to: [])
        }
    }

    /// Goes back to the flat picture a moment after the last drag.
    private func scheduleFoldReturn() {
        foldReturn?.cancel()
        foldReturn = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.foldReturnAfter)
            guard !Task.isCancelled, let self, !self.dragging else { return }
            self.endFolding()
        }
    }

    /// Folds the simulator to the angle the 3D Duo is at, held the way the Duo is shown: with its
    /// hinge upright, like a book, the outer screen is portrait and the inner one landscape; with the
    /// hinge across, like a laptop, the inner one is portrait. Closed, it is always held upright: the
    /// outer screen's home screen is upright only. The Mac decides how the device is held from the
    /// posture and the shape asked for.
    ///
    /// While a finger is still folding (`settled` false) only the hinge is moved. Closed or opened
    /// flat, the 3D Duo is told how the picture will be held, and turns to it once it has finished
    /// folding, before the picture arrives; the picture then comes up upright on it.
    private func foldTo(_ degrees: Double, settled: Bool = true) {
        let upright = surface.fold?.hingeIsUpright ?? true
        let request: MirrorFoldRequest
        foldWide = nil
        if !settled {
            request = MirrorFoldRequest(posture: MirrorFoldRequest.angle, degrees: degrees.rounded())
        } else if degrees <= 5 {
            request = MirrorFoldRequest(posture: MirrorFoldRequest.closed, orientation: MirrorRotationRequest.portrait)
            surface.fold?.turnWhenFolded(upright: true)
        } else if degrees >= 175 {
            // Open flat, it is held to fit the room when Fit to Screen is on: the room as it is now.
            let fits = fitsToScreen && !MirrorPlatform.current.roomFollowsPicture && showing?.canRotate == true && turnedByHand != showing?.udid
            let wide = fits ? roomIsWide : upright
            foldWide = wide
            if fits { lastFit = nil }
            request = MirrorFoldRequest(posture: MirrorFoldRequest.open, orientation: wide ? MirrorRotationRequest.landscape : MirrorRotationRequest.portrait)
            surface.fold?.turnWhenFolded(upright: wide)
        } else {
            request = MirrorFoldRequest(posture: upright ? MirrorFoldRequest.book : MirrorFoldRequest.tabletop, degrees: degrees.rounded())
        }
        foldSent = (degrees, Date())
        foldWanted = degrees
        client?.fold(request)
    }

    /// The line under the 3D Duo: how to fold it, or why the screen lit is not the one expected.
    public var foldNote: String {
        if foldWanted == nil, let screen, let degrees = screen.degrees, screen.role == "outer", degrees > 20 {
            return "iOS lights the outer screen below half open. Open it further for the inner screen."
        }
        return "Drag a half, or pinch, to fold it. \(MirrorPlatform.current.tapWord) Done to use the simulator again."
    }

    /// Folds the simulator to an angle chosen with a button, moving the 3D Duo there too.
    public func setFold(_ degrees: Double) {
        guard folding else { return }
        surface.fold?.set(degrees)       // reports back through `onFold`
        scheduleFoldReturn()
    }

    /// Whether the simulator is where it was last asked to be.
    private func foldArrived(_ screen: MirrorScreenState) -> Bool {
        guard let wanted = foldWanted, let degrees = screen.degrees else { return true }
        if wanted <= 5 { return degrees <= 5 && screen.role == "outer" }
        if wanted >= 175 { return degrees >= 175 && screen.role == "inner" && foldWide.map { $0 == (screen.width > screen.height) } ?? true }
        return abs(degrees - wanted) <= 5 && (wanted < DuoFold.lowestOpen || screen.role == "inner")
    }

    /// Whether the picture now decoded is of the screen the Mac last named. The Mac names the screen
    /// a moment before the first frame of it arrives; until then the picture is the other screen's,
    /// which has another shape.
    private var pictureIsOfScreen: Bool {
        guard let screen, screen.width > 0, screen.height > 0, videoSize.width > 0, videoSize.height > 0 else { return true }
        return abs(videoSize.width / videoSize.height - screen.width / screen.height) < 0.04
    }

    /// Moves the 3D Duo's picture to the screen the simulator now lights, and turns the Duo to the
    /// way that picture is held if it is not already, once that screen's picture is the one
    /// arriving, or after half a second whatever the picture.
    private func syncFoldModel() {
        modelSync?.cancel()
        guard folding, let screen else { return }
        // While a fold is on its way, the screen it is leaving is of no interest: as the simulator
        // shuts its inner screen may turn, and as it opens its outer one may, on the way out.
        if let wanted = foldWanted, (wanted <= 5) == (screen.role == "inner") { return }
        let show = { [weak self] in
            guard let self, self.folding, let screen = self.screen else { return }
            self.surface.fold?.show(outerLit: screen.role == "outer", pictureIsWide: screen.width > screen.height)
        }
        if pictureIsOfScreen { show(); return }
        modelSync = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            show()
        }
    }

    /// True while the Mac's menu, or a screen behind it, is what is on screen.
    public var showsHub: Bool {
        state == .connected && choosing && progress == nil
    }

    /// True while a simulator this viewer may leave or shut down is on screen.
    public var canLeaveByChoice: Bool {
        guard let showing else { return false }
        return state == .connected && !choosing && showing.canChoose && !showing.udid.isEmpty
    }

    /// True once a frame of the simulator now shown has been decoded.
    public var hasPicture: Bool { state == .connected && pictureSeen && !choosing }
    private var pictureSeen = false

    /// What the Mac said it is and can do. Nil until it says, and for good with an `axe` from before 2.4.
    public private(set) var hostHello: MirrorHello?
    /// How the Mac's Wireless Bridge is, as it last said; nil until it has, and from a Mac that
    /// has none.
    public private(set) var bridge: MirrorBridgeState?

    /// Asks the Mac again whether its Wireless Bridge is running: it does not say when that changes.
    public func askBridge() {
        guard hostHello?.has(.developerVPN) == true else { return }
        client?.requestBridgeState()
    }
    /// Asks the Mac which signing key it has. It answers, and whoever keeps the key decides
    /// from the answer what to send (`onSigningState`).
    public func askSigning() {
        guard hostHello?.has(.signing) == true, MirrorPlatform.current.signingKeys != nil else { return }
        client?.requestSigningState()
    }
    /// Called with the Mac's answer. What it returns is sent to the Mac.
    public var onSigningState: ((MirrorSigningState) -> SigningSend?)?
    /// Called with it, for whoever keeps the list of paired Macs.
    public var onHostHello: ((MirrorHello, _ vpnHostID: String?) -> Void)?

    public func start(destination: StreamDestination, identity: Data, ownRelays: [String], vpnDeviceID: String? = nil) {
        guard client == nil else { return }
        let client = MirrorClient(target: destination.target, identity: identity, ownRelays: ownRelays,
                                  renderer: surface.renderer)
        client.hello = MirrorPlatform.current.hello
        client.vpnDeviceID = vpnDeviceID
        client.onHello = { [weak self] hello, vpnHostID in
            self?.hostHello = hello
            self?.onHostHello?(hello, vpnHostID)
            // A Mac with the bridge is asked about it at once, so that the Developer VPN's screen
            // opens knowing, and not a moment after.
            if hello.has(.developerVPN) { self?.client?.requestBridgeState() }
            self?.askSigning()
        }
        client.onSigningState = { [weak self] state in
            guard let self, let send = self.onSigningState?(state) else { return }
            self.client?.send(send)
        }
        client.onBridgeState = { [weak self] state in self?.bridge = state }
        client.onState = { [weak self] state in
            guard let self else { return }
            self.state = state
            // Once for each connection: the Mac then sends the builds again whenever they change.
            if state == .connected, !self.askedForBuilds {
                self.askedForBuilds = true
                self.client?.requestBuilds()
            } else if state != .connected {
                // What the Mac last said of its bridge is kept: its steps are done on this device
                // and one of them, turning Wi-Fi off, is what drops this connection. The Mac is
                // asked again as soon as it is back.
                self.askedForBuilds = false
                self.askedForIdentity = false
                // A fetch under way waits for the Mac to come back, with what has arrived kept.
                if self.fetch != nil {
                    self.fetchWaits = true
                    self.fetchRate = nil
                }
            }
            if state != .connected {
                self.listExpected = true        // the Mac says afresh what it shows when it is back
                self.stopFolding()
                self.pictureSeen = false
                if self.progress != nil {
                    self.choiceProblem = MirrorProblem(code: MirrorProblem.other, title: "The connection dropped",
                                                       message: "\(destination.title) stopped answering before it finished. It may still have done it.", action: MirrorProblem.retry)
                }
                self.progress = nil     // the Mac drops a choice when its viewer goes away
                self.busy = [:]
            }
        }
        client.onShowing = { [weak self] showing in
            guard let self else { return }
            self.showing = showing
            self.choosing = false
            self.listExpected = false
            self.choiceAnswered = true
            self.progress = nil
            self.choiceProblem = nil
            self.pictureSeen = false
            self.screen = nil
            self.health = nil
            self.unansweredSince = nil
            self.stopFolding()
        }
        client.onPicture = { [weak self] in self?.pictureSeen = true }
        client.onHealth = { [weak self] health in
            guard let self else { return }
            self.health = health.responding ? nil : health
            self.unansweredSince = health.responding ? nil : (self.unansweredSince ?? Date())
        }
        client.onHostLoad = { [weak self] load in self?.hostLoad = load }
        client.onBuilds = { [weak self] builds in self?.received(builds) }
        client.onBuildOffered = { [weak self] offer in self?.offered(offer) }
        client.onOfferResult = { [weak self] result in
            guard let self, self.passingOn == result.id else { return }
            self.passingOn = nil
            self.passedOn = result
        }
        client.onInstallIdentity = { [weak self] identity in self?.gotInstallIdentity(identity) }
        client.onInstallIdentityFailed = { [weak self] message in self?.identityProblem = message }
        client.onBuildPiece = { [weak self] piece in self?.gotPiece(piece) }
        client.onFetchFailed = { [weak self] failure in self?.fetchFailed(failure) }
        client.onScreen = { [weak self] screen in
            guard let self else { return }
            self.screen = screen
            if self.foldArrived(screen) { self.foldWanted = nil }
            self.syncFoldModel()
        }
        client.onSimulators = { [weak self] list in
            guard let self else { return }
            self.simulatorListsSeen += 1
            self.list = list
            self.busy = [:]         // the list is sent when a shut-down or a delete is done
            // A list can arrive after a simulator has been opened: the answer to a refresh, or to
            // a shut-down of another simulator, asked for a moment before. The Mac is still
            // showing the simulator then, and going back to the list would hide it. The list
            // takes the screen only when this device is choosing, or the Mac has let its
            // simulator go: on a new connection, or because another device took it away.
            guard MirrorViewerRules.listTakesScreen(choosing: self.choosing, expected: self.listExpected, showingSimulator: self.showing != nil) else { return }
            self.listExpected = false
            self.client?.stoppedWatching()
            self.stopFolding()
            self.choosing = true
            self.pictureSeen = false
        }
        client.onProgress = { [weak self] progress in
            guard let self else { return }
            if progress.step != "foldFailed" { self.choiceAnswered = true }
            // Another device shut down, deleted or restarted the simulator on screen: the list follows.
            if progress.step == "failed", progress.problem?.code == MirrorProblem.takenAway { self.listExpected = true }
            if progress.step == "foldFailed" {
                self.foldWanted = nil
                self.syncFoldModel()        // whatever the simulator shows now is what the 3D Duo shows
                self.showFoldProblem("\(Self.problem(in: progress).title). Try again.")
            } else if progress.step == "failed" {
                // A failed choice may have changed what is running, so the list is read again. A
                // list that itself could not be read is not asked for again, or it would be for ever.
                let choiceFailed = self.progress != nil || !self.busy.isEmpty
                self.progress = nil
                self.busy = [:]
                self.choiceProblem = Self.problem(in: progress)
                if choiceFailed { self.client?.requestSimulators() }
            } else {
                self.progress = progress
            }
        }
        client.onStats = { [weak self] stats in
            guard let self else { return }
            self.stats = stats
            if stats.framesPerSecond > 0 { self.pictureSeen = true }
        }
        client.onVideoSize = { [weak self] size in
            guard let self else { return }
            self.videoSize = size
            self.surface.videoSize = size
            self.syncFoldModel()
        }
        surface.onTouch = { [weak client, weak self] kind, points, size, time in
            // A finger on the picture itself takes over from the trackpad's pointer.
            if kind == 1 { self?.pointer.hide() }
            client?.touch(kind: kind, points: points, in: size, at: time)
        }
        // The pointer's touches are shares of the picture, so they are sent as points in a view one point square.
        pointer.send = { [weak client] kind, share, time in client?.touch(kind: kind, points: [share], in: CGSize(width: 1, height: 1), at: time) }
        pointer.pictureSize = { [weak surface] in surface?.pictureSize ?? .zero }
        pointer.onChange = { [weak surface] place, pressed in surface?.showPointer(at: place, pressed: pressed) }
        surface.onKey = { [weak client] usage, isDown in client?.pressKey(usage: usage, isDown: isDown) }
        surface.onPane = { [weak client] size, hertz in client?.setPane(size, displayHertz: hertz) }
        self.client = client
        client.start()
    }

    public func stop() {
        stopFetch(keepingPart: false)
        client?.stop()
        client = nil
    }

    // MARK: Choosing a simulator

    /// Opens a simulator from the list. The Mac boots it first if it is shut down.
    public func open(_ simulator: MirrorSimulator) {
        asked = .open(simulator)
        choiceProblem = nil
        pictureSeen = false
        plan = simulator.booted ? ["opening"] : ["booting", "opening"]
        progress = MirrorSimulatorProgress(step: simulator.booted ? "opening" : "booting", udid: simulator.udid, name: simulator.name)
        client?.choose(MirrorSimulatorChoice(udid: simulator.udid))
        watchChoice()
    }

    /// A choice the Mac never answers would leave its progress on screen for ever. If the Mac has
    /// said nothing about it within `choiceAnswerLimit` seconds, the list comes back with a message.
    private func watchChoice() {
        choiceAnswered = false
        choiceWatch?.cancel()
        choiceWatch = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.choiceAnswerLimit * 1_000_000_000)
            guard !Task.isCancelled, let self, !self.choiceAnswered, self.progress != nil, self.choosing else { return }
            self.progress = nil
            self.choiceProblem = MirrorProblem(code: MirrorProblem.other, title: "Your Mac did not answer",
                                               message: "It may be asleep, or AXe may have stopped on it.", action: MirrorProblem.retry)
            self.client?.requestSimulators()
        }
    }

    /// Has the Mac create a simulator, boot it and show it.
    public func create(name: String, deviceType: MirrorDeviceType, runtime: MirrorRuntime) {
        asked = .create(name, deviceType, runtime)
        choiceProblem = nil
        pictureSeen = false
        let shown = name.trimmingCharacters(in: .whitespacesAndNewlines)
        plan = ["creating", "booting", "opening"]
        progress = MirrorSimulatorProgress(step: "creating", name: shown.isEmpty ? deviceType.name : shown)
        client?.choose(MirrorSimulatorChoice(name: shown, deviceType: deviceType.id, runtime: runtime.id))
        watchChoice()
    }

    /// Leaves the simulator on screen and goes back to the Mac's list. The simulator stays booted
    /// unless `shutDown` says otherwise.
    public func leave(shutDown: Bool) {
        let udid = showing?.udid ?? ""
        choosing = true
        pictureSeen = false
        progress = nil
        if shutDown, !udid.isEmpty {
            busy[udid] = MirrorSimulatorAction.shutDown
            client?.manage(MirrorSimulatorAction(action: MirrorSimulatorAction.shutDown, udid: udid))
        } else {
            client?.leaveSimulator()
        }
    }

    private func showFoldProblem(_ message: String) {
        foldProblem = message
        foldProblemTimer?.cancel()
        foldProblemTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            self?.foldProblem = nil
        }
    }

    /// Restarts a simulator from the list: shut down, by force if it no longer answers, then booted
    /// and opened.
    public func restart(_ simulator: MirrorSimulator) {
        asked = .restart(simulator)
        choiceProblem = nil
        pictureSeen = false
        plan = ["restarting", "booting", "opening"]
        progress = MirrorSimulatorProgress(step: "restarting", udid: simulator.udid, name: simulator.name)
        restartedHere.insert(simulator.udid)
        client?.manage(MirrorSimulatorAction(action: MirrorSimulatorAction.restart, udid: simulator.udid))
        watchChoice()
    }

    /// Restarts the Mac's simulator service, then has the simulator booted and opened again. The
    /// caller has asked first: every simulator on the Mac shuts down.
    public func restartService(for simulator: MirrorSimulator) {
        asked = .restartService(simulator)
        choiceProblem = nil
        pictureSeen = false
        choosing = true
        health = nil
        plan = ["restarting", "booting", "opening"]
        progress = MirrorSimulatorProgress(step: "restarting", udid: simulator.udid, name: simulator.name)
        client?.manage(MirrorSimulatorAction(action: MirrorSimulatorAction.restartService, udid: simulator.udid))
        watchChoice()
    }

    /// Asks whether to restart the Mac's simulator service for the simulator on screen.
    public func askToRestartServiceForShowing() {
        guard canLeaveByChoice, let showing else { return }
        confirmingServiceRestart = MirrorSimulator(udid: showing.udid, name: showing.name, booted: true, model: showing.model, os: "")
    }

    /// Restarts the simulator on screen, as `restart` does one in the list.
    public func restartShowing() {
        guard canLeaveByChoice, let showing else { return }
        choosing = true
        health = nil
        restart(MirrorSimulator(udid: showing.udid, name: showing.name, booted: true, model: showing.model, os: ""))
    }

    /// Shuts a simulator in the list down. It stays on the Mac.
    public func shutDown(_ simulator: MirrorSimulator) {
        asked = .shutDown(simulator)
        choiceProblem = nil
        busy[simulator.udid] = MirrorSimulatorAction.shutDown
        client?.manage(MirrorSimulatorAction(action: MirrorSimulatorAction.shutDown, udid: simulator.udid))
    }

    /// Deletes a simulator from the Mac, with everything in it. The caller has asked first.
    public func delete(_ simulator: MirrorSimulator) {
        asked = .delete(simulator)
        choiceProblem = nil
        busy[simulator.udid] = MirrorSimulatorAction.delete
        client?.manage(MirrorSimulatorAction(action: MirrorSimulatorAction.delete, udid: simulator.udid))
    }

    public func refreshSimulators() {
        asked = .list
        choiceProblem = nil
        client?.requestSimulators()
    }

    /// How many lists of simulators and of builds the Mac has sent, so that a refresh can wait for
    /// the next of each.
    @ObservationIgnored private var simulatorListsSeen = 0
    @ObservationIgnored private var buildListsSeen = 0

    /// A pull to refresh, on any list of the Mac's simulators or builds: asks the Mac for its
    /// builds again, and for its simulators too where this device is choosing one, and returns
    /// when the Mac has answered, which is when the spinner goes (`MirrorViewerRules.refreshIsOver`).
    /// Builds also arrive by themselves within a few seconds of being published; simulators do
    /// not, so one booted, shut down or made on the Mac shows after a pull.
    public func refresh() async {
        guard state == .connected else { return }
        let simulators = choosing
        let lists = simulatorListsSeen, buildLists = buildListsSeen
        if simulators { refreshSimulators() }
        client?.requestBuilds()
        let started = Date()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
            // A list that could not be read is an answer too: it is said at the top of the list.
            let answered = (!simulators || simulatorListsSeen != lists || choiceProblem != nil) && buildListsSeen != buildLists
            if MirrorViewerRules.refreshIsOver(waited: Date().timeIntervalSince(started), answered: answered, connected: state == .connected) { return }
        }
    }

    /// The problem a failure carries. A Mac from before problems were sent gives only its own
    /// words, which are worked out the same way here.
    private static func problem(in progress: MirrorSimulatorProgress) -> MirrorProblem {
        progress.problem ?? MirrorProblem.describe(doing: progress.doing ?? (progress.step == "foldFailed" ? "fold" : "open"), errorCode: "",
                                                   technical: progress.message ?? "", name: progress.name)
    }

    /// The button a problem offers, and what it does; nil when there is nothing to do from here.
    public var problemAction: (title: String, run: () -> Void)? {
        guard let problem = choiceProblem, let action = problem.action else { return nil }
        switch action {
        case MirrorProblem.restart:
            let simulator: MirrorSimulator? = switch asked {
            case .open(let s), .restart(let s), .shutDown(let s), .delete(let s), .restartService(let s): s
            default: nil
            }
            guard let simulator else { return ("Try Again", { [weak self] in self?.askAgain() }) }
            return ("Restart Simulator", { [weak self] in self?.restart(simulator) })
        case MirrorProblem.restartService:
            guard case .restart(let simulator) = asked else { return ("Try Again", { [weak self] in self?.askAgain() }) }
            return ("Restart Simulator Service…", { [weak self] in self?.confirmingServiceRestart = simulator })
        case MirrorProblem.refresh:
            return ("Update List", { [weak self] in self?.refreshSimulators() })
        default:
            return ("Try Again", { [weak self] in self?.askAgain() })
        }
    }

    public func dismissProblem() { choiceProblem = nil }

    /// Asks the Mac again for what last failed.
    private func askAgain() {
        switch asked {
        case .list: refreshSimulators()
        case .open(let simulator): open(simulator)
        case .create(let name, let deviceType, let runtime): create(name: name, deviceType: deviceType, runtime: runtime)
        case .shutDown(let simulator): shutDown(simulator)
        case .delete(let simulator): delete(simulator)
        case .restart(let simulator): restart(simulator)
        case .restartService(let simulator): restartService(for: simulator)
        }
    }
}
