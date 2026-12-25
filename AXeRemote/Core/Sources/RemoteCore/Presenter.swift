import Foundation

/// The colour of a row's status: grey, green, blue, amber or red.
public enum Tone: String, Equatable, Sendable { case off, good, busy, warn, bad }

/// The one button a row may show.
public enum RowAction: Equatable, Sendable { case tryNow, startAgain, setUp, pair }

/// What the menu bar icon says without the menu being opened.
public enum IconState: Equatable, Sendable { case off, on, connected, working, attention }

/// A start or stop that has been sent and has not yet shown in the status.
public enum PendingChange: Equatable, Sendable { case starting, stopping }

public struct ServiceRow: Equatable, Sendable {
    public var kind: ServiceKind
    public var status: String
    public var tone: Tone
    public var detail: String
    public var isOn: Bool
    public var canToggle: Bool
    public var action: RowAction?
    /// Offer the service's log, for a service that keeps failing.
    public var showsLog = false
    /// A device or Xcode is using it now.
    public var inUse = false
    /// A device or Xcode is connected to it, in use or not.
    public var connected = false
    /// Counting down to another try: the view shows the seconds itself.
    public var retryAt: Date?
    /// A code to type on the device, for a first-time pairing with Xcode: "123 456".
    public var code: String?
}

public struct MenuPresentation: Equatable, Sendable {
    public var summary: String
    public var icon: IconState
    public var server: ServiceRow
    public var bridge: ServiceRow
    /// No valid Xcode is selected on this Mac: said above the services, with how to select one.
    public var needsXcode = false

    public subscript(kind: ServiceKind) -> ServiceRow { kind == .server ? server : bridge }
}

/// Everything the menu shows, worked out from what is known. Nothing here reads a clock, a file
/// or a process, so each state in the mock-ups is one test.
public enum Presenter {
    public struct Input: Sendable {
        public var status: RemoteStatus?
        public var plans: [ServiceKind: ServicePlan]
        public var pending: [ServiceKind: PendingChange]
        public var setup: BridgeSetup?
        /// How many devices are paired; nil while that is not known.
        public var paired: Int?
        public var online: Bool
        public var problem: AxeProblem?
        public var now: Date
        public var timing: RetryTiming

        public init(status: RemoteStatus? = nil, plans: [ServiceKind: ServicePlan] = [:], pending: [ServiceKind: PendingChange] = [:],
                    setup: BridgeSetup? = nil, paired: Int? = nil, online: Bool = true, problem: AxeProblem? = nil,
                    now: Date = Date(), timing: RetryTiming = .init()) {
            self.status = status
            self.plans = plans
            self.pending = pending
            self.setup = setup
            self.paired = paired
            self.online = online
            self.problem = problem
            self.now = now
            self.timing = timing
        }
    }

    static let serverAbout = "Share this Mac's simulators and builds with AXe Mirror."
    public static let xcodeTitle = "No valid Xcode is selected"
    public static let xcodeDetail = "AXe uses the Xcode selected on this Mac. Select one with xcode-select in Terminal, for example:"
    public static let xcodeCommand = "sudo xcode-select -s /Applications/Xcode.app"
    static let bridgeAbout = "Keep Xcode connected to your iPhone away from home."

    public static func menu(_ input: Input) -> MenuPresentation {
        let server = row(.server, input), bridge = row(.bridge, input)
        let rows = [server, bridge]
        let wanted = rows.filter(\.isOn)

        var icon = IconState.off
        if !wanted.isEmpty { icon = .on }
        if rows.contains(where: \.connected) { icon = .connected }
        if rows.contains(where: \.inUse) { icon = .working }
        if rows.contains(where: { $0.tone == .bad || ($0.tone == .warn && $0.isOn) }) { icon = .attention }

        let summary: String
        if input.problem != nil {
            summary = "Unavailable"
        } else if input.status == nil {
            summary = "Checking"
        } else if input.status?.needsXcode == true {
            summary = "Needs Xcode"
        } else if let troubled = rows.first(where: { $0.tone == .bad }) ?? rows.first(where: { $0.tone == .warn && $0.isOn }) {
            summary = ["Reconnecting", "Restarting"].contains(troubled.status) ? troubled.status : "Needs attention"
        } else if rows.contains(where: \.inUse) {
            summary = "In use"
        } else if rows.contains(where: \.connected) {
            summary = "Connected"
        } else {
            switch (server.isOn, bridge.isOn) {
            case (true, true): summary = "Both on"
            case (false, false): summary = "Both off"
            case (true, false): summary = "Server on"
            case (false, true): summary = "Bridge on"
            }
        }
        return MenuPresentation(summary: summary, icon: icon, server: server, bridge: bridge,
                                needsXcode: input.problem == nil && input.status?.needsXcode == true)
    }

    public static func row(_ kind: ServiceKind, _ input: Input) -> ServiceRow {
        let plan = input.plans[kind] ?? ServicePlan()
        let pending = input.pending[kind]
        var row = ServiceRow(kind: kind, status: "Off", tone: .off, detail: kind == .server ? serverAbout : bridgeAbout,
                             isOn: plan.wanted, canToggle: pending == nil)

        if let problem = input.problem {
            row.status = "Unavailable"
            row.tone = .bad
            row.detail = (problem.errorDescription ?? "axe cannot be used.") + " Choose another copy in Settings."
            row.isOn = false
            row.canToggle = false
            return row
        }
        guard let entry = input.status?[kind] else {
            row.status = "Checking"
            row.detail = ""
            row.canToggle = false
            return row
        }
        if entry.state == .external {
            row.status = "Running in Terminal"
            row.tone = .good
            row.detail = "It was started outside the AXe app. Stop it there to control it here."
            row.isOn = true
            row.canToggle = false
            return row
        }
        if let reason = plan.gaveUp {
            row.status = "Stopped"
            row.tone = .bad
            row.detail = "It stopped \(input.timing.giveUpAfter) times in a row, so it has been left off."
            if !reason.isEmpty, !reason.hasPrefix("It stopped unexpectedly") { row.detail += " " + reason }
            row.action = .startAgain
            row.showsLog = true
            return row
        }
        guard plan.wanted else {
            if pending == .stopping {
                row.status = "Stopping"
                row.detail = ""
            } else if plan.stoppedElsewhere {
                row.detail = "It was stopped from Terminal."
            } else if kind == .bridge, let problem = input.setup?.problem, problem.clearedByLooking != true {
                row.status = "Not set up"
                row.tone = .warn
                row.detail = problem.message
                row.action = problem.setUp != false ? .setUp : nil
            }
            return row
        }

        // Wanted from here on.
        if input.status?.needsXcode == true, !entry.isUp {
            row.status = "Needs Xcode"
            row.tone = .warn
            row.detail = "It starts once an Xcode is selected."
            return row
        }
        if let retryAt = plan.retryAt, !entry.isUp {
            let seconds = max(0, Int(retryAt.timeIntervalSince(input.now).rounded(.up)))
            row.status = "Restarting"
            row.tone = .warn
            row.detail = (plan.lastFailure ?? "It stopped unexpectedly.")
                + (seconds == 0 ? " Trying again now." : " Trying again in \(seconds) second\(seconds == 1 ? "" : "s").")
            row.action = .tryNow
            row.retryAt = retryAt
            return row
        }
        guard entry.isUp else {
            row.status = "Starting"
            row.tone = .busy
            row.detail = ""
            return row
        }
        switch kind {
        case .server: server(&row, entry, input)
        case .bridge: bridge(&row, entry, input)
        }
        return row
    }

    private static func server(_ row: inout ServiceRow, _ entry: ServiceEntry, _ input: Input) {
        let devices = entry.devices ?? []
        switch entry.state {
        case .starting, .running:
            row.status = "Starting"
            row.tone = .busy
            row.detail = entry.detail ?? ""
        case .offline:
            row.status = "Reconnecting"
            row.tone = .warn
            row.detail = entry.detail ?? "This Mac is offline. It reconnects by itself."
        case _ where !input.online:
            row.status = "Reconnecting"
            row.tone = .warn
            row.detail = "This Mac is offline. It reconnects by itself."
        case .connected where !devices.isEmpty:
            row.connected = true
            if let using = devices.first(where: { $0.simulator != nil }), let simulator = using.simulator {
                row.status = "In use"
                row.tone = .busy
                row.inUse = true
                let path = using.path == "relay" ? " · through a relay" : using.path == "direct" ? " · direct connection" : ""
                row.detail = "\(using.name) is using \(simulator)" + path
                if devices.count > 1 { row.detail += " · \(devices.count) devices connected" }
            } else {
                row.status = "Connected"
                row.tone = .good
                row.detail = names(devices.map(\.name)) + " \(devices.count == 1 ? "is" : "are") connected."
            }
        default:
            row.status = "Ready"
            row.tone = .good
            if input.paired == 0 {
                row.detail = "No device is paired yet."
                row.action = .pair
            } else {
                row.detail = "No devices connected. Open AXe Mirror on your iPhone to start."
            }
        }
    }

    /// What `axe` says of the bridge, laid out: its title, tone and sentence are made there,
    /// so that this app and `axe remote status` say the same.
    private static func bridge(_ row: inout ServiceRow, _ entry: ServiceEntry, _ input: Input) {
        row.status = entry.title ?? "Running"
        row.tone = entry.tone.flatMap(Tone.init(rawValue:)) ?? .good
        row.detail = entry.xcodePairing?.prompt ?? entry.detail ?? ""
        row.code = entry.xcodePairing?.shown
        row.connected = entry.state == .ready
        row.inUse = row.connected && entry.busy == true
    }

    /// "iPhone Duo", "iPhone Duo and iPad Pro", "iPhone Duo, iPad Pro and 2 more".
    static func names(_ all: [String]) -> String {
        switch all.count {
        case 0: ""
        case 1: all[0]
        case 2: "\(all[0]) and \(all[1])"
        default: "\(all[0]), \(all[1]) and \(all.count - 2) more"
        }
    }
}

/// The last things that happened, newest first: what the services reported and what the AXe app
/// did about them. Kept while the app runs.
public struct ActivityLog: Equatable, Sendable {
    public static let limit = 40
    public private(set) var items: [ActivityItem] = []

    public init() {}

    /// Adds what is new. A service repeats its recent activity in every status, so the same line
    /// arrives many times and is kept once.
    public mutating func merge(_ incoming: [ActivityItem]) {
        var seen = Set(items)
        let fresh = incoming.filter { seen.insert($0).inserted }
        guard !fresh.isEmpty else { return }
        items = Array((items + fresh).sorted { $0.at > $1.at }.prefix(Self.limit))
    }

    public mutating func note(_ text: String, at date: Date) {
        merge([ActivityItem(at: date, text: text)])
    }

    /// "Now" for the last minute, then the time of day.
    public static func label(for date: Date, now: Date, calendar: Calendar = .current) -> String {
        if now.timeIntervalSince(date) < 60 { return "Now" }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}
