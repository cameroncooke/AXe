import Foundation
// Shared with the AXe Mirror app: this file is compiled into the Mac's `axe` and into the viewer.

/// Decisions the viewer app makes that need no device to judge, kept here so that the Mac's tests
/// cover them: the app has no tests of its own.
public enum MirrorViewerRules {
    /// Whether a list of simulators from the Mac takes the screen.
    ///
    /// A list can arrive after a simulator has been opened: the answer to a refresh, or to shutting
    /// another simulator down, asked for a moment before. The Mac is still showing the simulator
    /// then, and going back to the list would hide it. So a list takes the screen only when this
    /// device is choosing, when no simulator is shown, or when the Mac has let its simulator go
    /// (`expected`): on a new connection, or because another device took it away.
    public static func listTakesScreen(choosing: Bool, expected: Bool, showingSimulator: Bool) -> Bool {
        choosing || expected || !showingSimulator
    }

    /// What to say when none of the names that should lead back to this device reached its own
    /// server. A certificate that is not trusted yet is the usual reason and needs no saying: the
    /// steps are on the screen. When instead none of the names could be found or connected to, the
    /// network is not leading them back to this device, as some company and hotel networks do
    /// not, and no amount of trusting helps.
    public static func setupHint(for failures: [URLError.Code]) -> String? {
        let network: Set<URLError.Code> = [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .timedOut, .notConnectedToInternet, .networkConnectionLost]
        guard !failures.isEmpty, failures.allSatisfy(network.contains) else { return nil }
        return "This network is in the way: it does not lead back to this device. Try another Wi-Fi, or mobile data."
    }

    /// The round trip and the clock offset one pong gives, or nil for a pong to drop. The Mac
    /// echoes the time this device sent (`sent`) and adds its own (`hostTime`). Numbers that are
    /// not numbers, or a round trip no connection has, are dropped: turned into whole
    /// milliseconds for the figures on screen, one of them stopped the app.
    public static func clockSample(sent: Double, hostTime: Double, received: Double) -> (roundTrip: Double, offset: Double)? {
        guard sent.isFinite, hostTime.isFinite, received.isFinite, (0...60).contains(received - sent) else { return nil }
        return (received - sent, hostTime - (sent + received) / 2)
    }

    /// Removes the builds this device has kept in `folder`, all but those whose IDs are in
    /// `keeping`. Each install left its build in the caches folder for good; iOS empties that
    /// folder only when the device is short of room. Returns how many went.
    @discardableResult
    public static func tidyBuilds(keeping: Set<String>, in folder: URL) -> Int {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return 0 }
        var removed = 0
        for file in files where file.pathExtension == "ipa" && file.lastPathComponent.hasPrefix("build-") {
            let id = String(file.deletingPathExtension().lastPathComponent.dropFirst("build-".count))
            if !keeping.contains(id), (try? FileManager.default.removeItem(at: file)) != nil { removed += 1 }
        }
        return removed
    }

    /// Where a fetch of a build starts, in bytes into its file, given what an earlier fetch of the
    /// same build left on the device (`onDisk`; nil when there is nothing). It carries on from the
    /// end of a part that is shorter than the build, and only for a build with a digest: the whole
    /// file is checked against it at the end, which is what makes a part from before safe to
    /// trust. A build's ID names one file for good, so a part is never of some other file. Anything
    /// else starts again from nothing.
    public static func fetchStart(onDisk: Int?, size: Int?, hasDigest: Bool) -> Int {
        guard hasDigest, let onDisk, let size, onDisk > 0, onDisk < size else { return 0 }
        return onDisk
    }

    /// How fast a fetch is going, in bytes a second, from where it had got to at a few recent
    /// moments (`at` in seconds, oldest first). Nil until there is a second of it to judge by, and
    /// while nothing is arriving.
    public static func fetchRate(_ samples: [(at: Double, received: Int)]) -> Int? {
        guard let first = samples.first, let last = samples.last, last.at - first.at >= 1, last.received > first.received else { return nil }
        return Int(Double(last.received - first.received) / (last.at - first.at))
    }

    /// The moments a fetch's speed is judged by, with a new one added: the last five seconds of
    /// them, and never fewer than two, so that a slow link, where a piece takes longer than that,
    /// still has a speed.
    public static func fetchSamples(_ samples: [(at: Double, received: Int)], adding sample: (at: Double, received: Int)) -> [(at: Double, received: Int)] {
        var kept = samples + [sample]
        while kept.count > 2, kept[1].at <= sample.at - 5 { kept.removeFirst() }
        return kept
    }

    /// How much of a build has come, of how much: "131 MB of 312 MB", or "131 MB" for a build
    /// whose size the Mac did not give.
    public static func fetchAmount(received: Int, size: Int) -> String {
        size > 0 ? "\(MirrorInstallRoom.size(min(received, size))) of \(MirrorInstallRoom.size(size))" : MirrorInstallRoom.size(received)
    }

    /// How far a fetch has got and how fast it is going: "42% · 4.2 MB/s". Without a speed, the
    /// share alone, and while the Mac is out of reach, that it is waited for.
    public static func fetchPace(received: Int, size: Int, rate: Int?, connected: Bool) -> String {
        let share = size > 0 ? "\(Int((min(1, Double(received) / Double(size)) * 100).rounded(.down)))%" : nil
        let pace = !connected ? "waiting for the Mac" : rate.flatMap { $0 > 0 ? "\(MirrorInstallRoom.size($0))/s" : nil }
        return [share, pace].compactMap { $0 }.joined(separator: " · ")
    }

    /// Whether a problem with one build is said on a screen: on that build's own screen (`build`,
    /// its ID), on the list of its app's builds (`app`, the bundle ID), or on a list of every app
    /// (neither). A problem said on another build's screen read as that build's own.
    public static func problemShows(for problem: MirrorBuild, build: String?, app: String?) -> Bool {
        if let build { return build == problem.id }
        if let app { return app == problem.bundleID }
        return true
    }

    /// How long iOS is given to fetch a build's manifest from this device after the build is
    /// offered to it, in seconds. It does so within a second or two, before it asks the person
    /// anything; the rest is allowance for a busy device.
    public static let handOverLimit: Double = 12

    /// Whether a build is a new copy of the app that would install it. iOS will not replace an
    /// app while its VPN extension runs, so that install waits on the VPN being off.
    public static func replacesThisApp(_ bundleID: String?, this: String? = Bundle.main.bundleIdentifier) -> Bool {
        guard let bundleID, let this else { return false }
        return bundleID == this
    }

    /// What to say when that time is up. Nothing when iOS fetched the manifest, as it then asks the
    /// person itself. When it connected and went away without asking for anything, that: it is
    /// what iOS does when it does not trust the certificate (measured on an iPhone, iOS 27.3).
    /// Otherwise that it never came, with what has been seen to clear it.
    public static func handOverProblem(fetched: Bool, hungUp: Bool) -> (title: String, message: String)? {
        guard !fetched else { return nil }
        if hungUp {
            return ("iOS would not take the build from this device",
                    "iOS connected for the build and hung up before asking for it, as it does when it does not trust your Mac’s certificate. Check that the certificate is still switched on in Settings, under General, About, Certificate Trust Settings, then try again.")
        }
        return ("iOS did not come for the build",
                "This device offered it to iOS, which never connected to fetch it, so it will not ask to install it. Try again. If it happens again, close AXe Mirror in the app switcher and open it, or restart this device.")
    }

    /// Whether a caller of the app's own build server is the device itself: its address is a
    /// loopback one, 127.x.x.x or ::1, as text, with or without an interface after a "%". Anything
    /// else, and no address at all, is somebody else.
    public static func isThisDevice(_ address: String?) -> Bool {
        guard var address = address?.lowercased(), !address.isEmpty else { return false }
        if let scope = address.firstIndex(of: "%") { address = String(address[..<scope]) }
        if address.hasPrefix("::ffff:") { address = String(address.dropFirst("::ffff:".count)) }     // an IPv4 caller on an IPv6 socket
        if address == "::1" { return true }
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil } && parts[0] == "127"
    }

    /// The simulator's iOS version as its Info screen says it: the runtime's name with its build
    /// in brackets, "iOS 27.3 (24D5040f)". A Mac that names no build gives the name alone, and
    /// one from before either was sent gives nothing.
    public static func versionLine(os: String, build: String) -> String {
        let os = os.trimmingCharacters(in: .whitespaces), build = build.trimmingCharacters(in: .whitespaces)
        return build.isEmpty || os.isEmpty ? os : "\(os) (\(build))"
    }

    /// The simulator's screen as its Info screen says it: its size in points, upright, and its
    /// scale when the Mac sent one: "402 × 874 points, 3x". Nil without a size.
    public static func screenLine(width: Double, height: Double, scale: Double) -> String? {
        guard width.isFinite, height.isFinite, width >= 1, height >= 1 else { return nil }
        let size = "\(Int(width.rounded())) × \(Int(height.rounded())) points"
        guard scale.isFinite, scale >= 1, scale <= 8 else { return size }
        return scale == scale.rounded() ? "\(size), \(Int(scale))x" : "\(size), \(String(format: "%.1f", scale))x"
    }

    /// Whether a pull to refresh is over. It lasts until the Mac has sent what was asked for
    /// (`answered`), and at least `refreshShows` seconds, so that the spinner is seen to have
    /// turned: a refresh that ended the moment it began looked as if nothing had been asked. It
    /// gives up after `refreshWaits`, and at once when the Mac is out of reach.
    public static func refreshIsOver(waited: Double, answered: Bool, connected: Bool) -> Bool {
        !connected || waited >= refreshWaits || (answered && waited >= refreshShows)
    }
    public static let refreshShows: Double = 0.6
    public static let refreshWaits: Double = 12

    /// How long the app waits for the Mac to say it has started on a choice, in seconds. The Mac
    /// first reads its list of simulators and allows itself `macListSeconds` for that before it
    /// says the Mac was slow: the app must wait longer, so that the Mac's own word comes first.
    public static let choiceAnswerSeconds: UInt64 = 35
    public static let macListSeconds: Double = 30
}
