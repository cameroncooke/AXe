import Foundation
// Shared with the AXe Mirror app: this file is compiled into the Mac's `axe` and into the viewer.

// A host started without `--udid` mirrors no simulator until the viewer chooses one. The viewer is
// sent the Mac's simulators and what a new one can be made from; it names a simulator to open, or
// a name, device and iOS version to create one from. The host boots the simulator if it has to and
// starts the stream. All of it travels on the control stream as JSON.

/// The message types this exchange adds to the stream's protocol (see `MirrorWire.swift`).
public enum MirrorMessage {
    /// Host to viewer: the simulators and runtimes, a `MirrorSimulatorList`.
    public static let simulators: UInt8 = 25
    /// Host to viewer: how the viewer's choice is coming along, a `MirrorSimulatorProgress`.
    public static let progress: UInt8 = 27
    /// Viewer to host: send the list again. No payload.
    public static let list: UInt8 = 31
    /// Viewer to host: open or create this simulator, a `MirrorSimulatorChoice`.
    public static let choose: UInt8 = 32
    /// Viewer to host: stop mirroring the simulator and send the list. No payload. The simulator
    /// stays booted.
    public static let leave: UInt8 = 34
    /// Viewer to host: shut a simulator down or delete it, a `MirrorSimulatorAction`. The host
    /// answers with the list as it then is, or with a `failed` progress message.
    public static let manage: UInt8 = 35
    /// Viewer to host: turn the simulator, a `MirrorRotationRequest`. The picture follows the
    /// screen whoever turns it, so the host does not answer.
    public static let rotate: UInt8 = 36
    /// Viewer to host: fold an iPhone Duo simulator, a `MirrorFoldRequest`. The picture and the
    /// next `screen` message show what happened.
    public static let fold: UInt8 = 37
    /// Host to viewer: which screen the picture is and how far the hinge is open, a
    /// `MirrorScreenState`. Sent when the stream starts and whenever either changes.
    public static let screen: UInt8 = 38
    /// Host to viewer: whether the simulator is answering, a `MirrorSimulatorHealth`. Sent when
    /// that changes; nothing is sent while it is.
    public static let health: UInt8 = 39
    /// Host to viewer: how busy the Mac is, a `MirrorHostLoad`. Sent when the stream starts and
    /// whenever the Mac becomes busy or stops being busy.
    public static let hostLoad: UInt8 = 46     // past 40 to 43, the viewer's touches and buttons
}

/// How busy the Mac is. `busy` says that a simulator that is slow may be starved rather than stuck.
/// `load` is the one-minute load average per processor core, and `cpu` the share of processor time
/// in use, from 0 to 1.
public struct MirrorHostLoad: Codable, Equatable, Sendable {
    public var busy: Bool
    public var load: Double
    public var cpu: Double

    public init(busy: Bool, load: Double, cpu: Double) {
        self.busy = busy
        self.load = load
        self.cpu = cpu
    }
}

/// Whether the Mac is busy, from a sample a second of its processor use and load per core. Busy
/// once the processors have been nearly all in use, with more work waiting than there are cores, for
/// `samplesToChange` seconds in a row; not busy again once both have been well down for as long.
/// A simulator starved like this answers late or not at all, the same as one that is stuck, so the
/// viewer says which is more likely (measured on 20 November 2026: load 5.8 per core, touches and
/// hinge reads timing out on a simulator that recovered once the load fell).
public struct MirrorBusyJudge: Equatable, Sendable {
    public private(set) var busy = false
    private var run = 0

    public init() {}

    public static let samplesToChange = 10

    /// Returns true when this sample changed whether the Mac is busy.
    public mutating func sample(cpu: Double, loadPerCore: Double) -> Bool {
        let looksBusy = loadPerCore > 1.5 && (cpu > 0.85 || loadPerCore > 3)
        let looksIdle = loadPerCore < 1.2 && cpu < 0.75
        let pointsOtherWay = busy ? looksIdle : looksBusy
        run = pointsOtherWay ? run + 1 : 0
        guard run >= Self.samplesToChange else { return false }
        busy.toggle()
        run = 0
        return true
    }
}

/// Whether the simulator on screen is answering the host. A simulator can stop answering, as one
/// whose system processes crash and restart for ever does: the picture stands still, touches are
/// refused, and reads of its screens and hinge time out. `reason` says what the host saw.
public struct MirrorSimulatorHealth: Codable, Equatable, Sendable {
    public var responding: Bool
    public var reason: String?

    public init(responding: Bool, reason: String? = nil) {
        self.responding = responding
        self.reason = reason
    }
}

/// Whether a simulator is answering, from the host's reads of its screens, its touches, its folds
/// and a process started in it now and then. Three failures in a row of reads or of touches, two
/// of the process, one fold that timed out or did not finish, or a touch connection that did not
/// open, and it is not answering; it is again once three reads in a row have worked and nothing
/// else is failing.
///
/// Refused touches count once for each `touchSpacing`, so the moves of one swipe are one failure
/// and not three. A process that starts in the simulator shows that it is alive, and clears what
/// touches and folds said before: the viewer's card for a simulator that is not answering sits
/// over the picture, where it keeps away the very touch that would otherwise have to clear it.
public struct MirrorResponsiveness: Equatable, Sendable {
    public private(set) var responding = true
    public private(set) var reason: String?
    private var readFailures = 0, readSuccesses = 0, touchFailures = 0, probeFailures = 0
    private var foldStuck = false, inputStuck = false
    private var lastTouchFailure: Double?

    public init() {}

    public static let failuresInARow = 3
    /// Refused touches closer together than this count as one.
    public static let touchSpacing: Double = 0.25
    /// How long the host waits for a simulator's touch connection to open before it says the
    /// simulator is not answering. A stuck simulator does not open one, and says nothing.
    public static let inputDeadline: Double = 20

    /// Returns true when this read changed whether the simulator is answering.
    public mutating func read(ok: Bool) -> Bool {
        if ok { readSuccesses += 1; readFailures = 0 } else { readFailures += 1; readSuccesses = 0 }
        return settle(why: "Its screens are not answering.")
    }

    public mutating func touch(ok: Bool, at time: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
        if ok {
            touchFailures = 0
            lastTouchFailure = nil
        } else if lastTouchFailure.map({ time - $0 >= Self.touchSpacing }) ?? true {
            touchFailures += 1
            lastTouchFailure = time
        }
        return settle(why: "It is refusing touches.")
    }

    /// A process started in the simulator, which needs its own launchd to answer: the screen
    /// reads are answered on the Mac's side and go on working while the simulator itself is frozen.
    public mutating func probe(ok: Bool) -> Bool {
        probeFailures = ok ? 0 : probeFailures + 1
        if ok {
            touchFailures = 0
            lastTouchFailure = nil
            foldStuck = false
        }
        return settle(why: "It is not answering at all.")
    }

    /// A fold that timed out stays against the simulator until a later fold finishes or a process
    /// starts in it: screen reads are no sign that it is answering again, as they go on working
    /// while it is stuck.
    public mutating func fold(timedOut: Bool) -> Bool {
        foldStuck = timedOut
        return settle(why: "Its hinge is not answering.")
    }

    /// Whether the touch connection opened: false when it has not within `inputDeadline`.
    public mutating func input(ready: Bool) -> Bool {
        inputStuck = !ready
        return settle(why: "Its touches are not answering.")
    }

    private mutating func settle(why: String) -> Bool {
        let stuck = readFailures >= Self.failuresInARow || touchFailures >= Self.failuresInARow || probeFailures >= 2 || foldStuck || inputStuck
        let before = responding
        if stuck, responding { responding = false; reason = why }
        if !stuck, !responding, readSuccesses >= Self.failuresInARow { responding = true; reason = nil }
        return before != responding
    }
}

/// How the viewer wants an iPhone Duo simulator folded. `posture` is one of the constants;
/// `degrees`, when given, is the hinge angle to set instead of the posture's own. Closed, the device
/// is held upright. Open flat, `orientation`, `portrait` or `landscape`, is the shape its inner
/// screen's picture is to have, and nil leaves the device held as it is. Book is half open and held
/// upright, with the fold down the middle of a wide picture; tabletop is half open and held on its
/// side, like a laptop, with the fold across a tall one. `angle` moves the hinge to `degrees` and
/// nothing else: iOS then lights whichever screen it lights at that angle.
public struct MirrorFoldRequest: Codable, Equatable, Sendable {
    public static let closed = "closed"
    public static let tabletop = "tabletop"
    public static let book = "book"
    public static let open = "open"
    public static let angle = "angle"

    public var posture: String
    public var degrees: Double?
    public var orientation: String?

    /// The hinge angle the request sets.
    public var hingeDegrees: Double {
        if let degrees { return min(180, max(0, degrees)) }
        switch posture {
        case Self.closed: return 0
        case Self.tabletop, Self.book, Self.angle: return 90
        default: return 180
        }
    }

    public init(posture: String, degrees: Double? = nil, orientation: String? = nil) {
        self.posture = posture
        self.degrees = degrees
        self.orientation = orientation
    }
}

/// The screen the picture shows. `role` is `main` on a simulator with one screen, and `outer` or
/// `inner` on an iPhone Duo. `width` and `height` are its upright size in points. `degrees` is the
/// hinge angle, nil when there is no hinge. `rotation` is how far the picture is turned clockwise
/// from the device held upright, in degrees, so a viewer can show the device turning; nil from a
/// Mac that does not say.
public struct MirrorScreenState: Codable, Equatable, Sendable {
    public var role: String
    public var width: Double
    public var height: Double
    public var degrees: Double?
    public var rotation: Int?

    /// Whether a Duo is bent short of flat.
    public var isBent: Bool { (degrees ?? 180) < 175 }

    public init(role: String, width: Double, height: Double, degrees: Double? = nil, rotation: Int? = nil) {
        self.role = role
        self.width = width
        self.height = height
        self.degrees = degrees
        self.rotation = rotation
    }
}

/// Which way the viewer wants the simulator turned: a quarter turn left or right, as Simulator.app's
/// Rotate Left and Rotate Right, or to landscape or portrait if it is not already.
public struct MirrorRotationRequest: Codable, Equatable, Sendable {
    public static let left = "left"
    public static let right = "right"
    public static let landscape = "landscape"
    public static let portrait = "portrait"

    public var to: String

    public init(to: String) {
        self.to = to
    }
}

/// One simulator on the Mac.
public struct MirrorSimulator: Codable, Equatable, Identifiable, Sendable {
    public var udid: String
    public var name: String
    public var booted: Bool
    public var model: String       // the device's name, such as "iPhone 18 Pro"
    public var os: String          // the runtime's name, such as "iOS 27.2"
    /// When the simulator was last booted, as simctl gives it (ISO 8601, UTC, so two of them
    /// compare as text); nil for one that has never run. The viewer puts recent ones first.
    public var lastUsed: String?
    public var id: String { udid }

    public init(udid: String, name: String, booted: Bool, model: String, os: String, lastUsed: String? = nil) {
        self.udid = udid
        self.name = name
        self.booted = booted
        self.model = model
        self.os = os
        self.lastUsed = lastUsed
    }
}

/// A kind of device a simulator can be made as.
public struct MirrorDeviceType: Codable, Equatable, Identifiable, Sendable {
    public var id: String          // CoreSimulator's identifier
    public var name: String
    public var family: String      // "iPhone" or "iPad"

    public init(id: String, name: String, family: String) {
        self.id = id
        self.name = name
        self.family = family
    }
}

/// An installed iOS version and the devices it can run on, newest device first.
public struct MirrorRuntime: Codable, Equatable, Identifiable, Sendable {
    public var id: String          // CoreSimulator's identifier
    public var name: String        // "iOS 27.2"
    public var deviceTypes: [MirrorDeviceType]

    public init(id: String, name: String, deviceTypes: [MirrorDeviceType]) {
        self.id = id
        self.name = name
        self.deviceTypes = deviceTypes
    }
}

/// What the viewer chooses from: the simulators, running ones first, and the runtimes a new one
/// can be made with, newest first.
public struct MirrorSimulatorList: Codable, Equatable, Sendable {
    public var simulators: [MirrorSimulator]
    public var runtimes: [MirrorRuntime]

    public init(simulators: [MirrorSimulator], runtimes: [MirrorRuntime]) {
        self.simulators = simulators
        self.runtimes = runtimes
    }
}

/// The viewer's choice. With `udid`, an existing simulator. Without, a new one: `deviceType` and
/// `runtime` are identifiers from the list, and an empty `name` means the device's own name.
public struct MirrorSimulatorChoice: Codable, Equatable, Sendable {
    public var udid: String?
    public var name: String?
    public var deviceType: String?
    public var runtime: String?

    /// The longest name a new simulator may be given.
    public static let nameLimit = 60

    /// The name as it will be used, or nil when it cannot be: too long, more than one line, or
    /// starting with a hyphen, which `simctl` would read as an option.
    public static func usableName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= nameLimit, !trimmed.hasPrefix("-"),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return trimmed
    }

    public init(udid: String? = nil, name: String? = nil, deviceType: String? = nil, runtime: String? = nil) {
        self.udid = udid
        self.name = name
        self.deviceType = deviceType
        self.runtime = runtime
    }
}

/// Something the viewer has done to a simulator other than open it. Shutting down the simulator on
/// screen is how a viewer leaves it without leaving it running. A deleted simulator is gone for
/// good, with everything in it, so the app asks first.
public struct MirrorSimulatorAction: Codable, Equatable, Sendable {
    public static let shutDown = "shutDown"
    public static let delete = "delete"
    /// Shut it down, forcing it if it does not stop, then boot and open it again.
    public static let restart = "restart"
    /// Restart the Mac's simulator service, for a simulator that a restart of its own did not
    /// bring back, then boot and open it again. Every simulator on the Mac shuts down with the
    /// service, so the app asks first.
    public static let restartService = "restartService"

    public var action: String
    public var udid: String

    public init(action: String, udid: String) {
        self.action = action
        self.udid = udid
    }
}

/// Something the Mac could not do, said for the person holding the viewer: they are not at the Mac
/// and cannot run a command there. `title` and `message` are plain words about what happened and
/// what it means for them; `action` is the one thing the viewer can offer to put it right, if there
/// is one; `detail` is the Mac's own technical message, which the app keeps behind Details.
public struct MirrorProblem: Codable, Equatable, Sendable {
    /// What went wrong, for the app to choose an icon by and for tests to check.
    public static let macSetup = "macSetup"               // Xcode's simulator tools did not start
    public static let simulatorGone = "simulatorGone"     // no longer on the Mac
    public static let runtimeMissing = "runtimeMissing"   // its iOS version is no longer installed
    public static let timedOut = "timedOut"               // did not start in time
    public static let wontStop = "wontStop"               // did not shut down, even when forced
    public static let cannotCreate = "cannotCreate"       // that name, device or iOS version cannot be used
    public static let noSpace = "noSpace"                 // the Mac's disk is full
    public static let foldFailed = "foldFailed"
    public static let takenAway = "takenAway"             // another device shut it down, deleted it or restarted it
    public static let other = "other"

    /// What the viewer can offer: `retry` does the same thing again, `restart` restarts the
    /// simulator by force, `restartService` restarts the Mac's simulator service (a viewer from
    /// before it existed offers Try Again in its place), `refresh` reads the list again.
    public static let retry = "retry"
    public static let restart = "restart"
    public static let restartService = "restartService"
    public static let refresh = "refresh"

    public var code: String
    public var title: String
    public var message: String
    public var action: String?
    public var detail: String?

    /// What a viewer is told when another paired device does something to the simulator it is
    /// watching: `action` is a `MirrorSimulatorAction`. Without this the picture froze and, after
    /// a while, the viewer said only that the simulator was not responding.
    public static func takenAway(name: String, action: String) -> MirrorProblem {
        switch action {
        case MirrorSimulatorAction.delete:
            return MirrorProblem(code: takenAway, title: "“\(name)” was deleted from another device", message: "It is no longer on your Mac.", action: nil, detail: nil)
        case MirrorSimulatorAction.restartService:
            return MirrorProblem(code: takenAway, title: "“\(name)” was shut down from another device", message: "Your Mac’s simulator service was restarted, which shuts down every simulator. Open it again to start it.", action: refresh, detail: nil)
        case MirrorSimulatorAction.restart:
            return MirrorProblem(code: takenAway, title: "“\(name)” was restarted from another device", message: "Open it again once it has started.", action: refresh, detail: nil)
        default:
            return MirrorProblem(code: takenAway, title: "“\(name)” was shut down from another device", message: "Open it again to start it.", action: refresh, detail: nil)
        }
    }

    /// The problem behind a failure. `doing` is what the Mac was asked for: `list`, `open`, `create`,
    /// `shutDown`, `delete`, `restart`, `restartService` or `fold`. `errorCode` and `technical` are the Mac's own error;
    /// `name` is the simulator's, when there is one.
    public static func describe(doing: String, errorCode: String, technical: String, name: String?) -> MirrorProblem {
        let it = name.map { "“\($0)”" } ?? "The simulator"
        let text = technical.lowercased()
        func problem(_ code: String, _ title: String, _ message: String, _ action: String?) -> MirrorProblem {
            MirrorProblem(code: code, title: title, message: message, action: action, detail: technical)
        }
        if errorCode == "xcodeUnavailable" {
            return problem(macSetup, "Your Mac can’t run its simulators right now",
                           "Xcode’s simulator tools did not start. This can happen for a moment while Xcode is being updated. If it stays, Xcode needs opening once on the Mac.", retry)
        }
        if text.contains("no space left") || text.contains("disk is full") || text.contains("not enough disk space") {
            return problem(noSpace, "Your Mac is out of disk space", "Free some space on the Mac, then try again.", retry)
        }
        if text.contains("runtime is not available") || text.contains("runtime profile not found") || text.contains("runtime path not found") {
            return problem(runtimeMissing, "\(it) can’t start",
                           "The iOS version it uses is no longer installed on your Mac, so it can’t be used from here. Make a new simulator instead.", refresh)
        }
        if text.contains("no longer on this mac") || text.contains("invalid device") || text.contains("is not a simulator’s udid") || text.contains("is not a simulator's udid") {
            return problem(simulatorGone, "That simulator is no longer on your Mac", "It was deleted since the list was read. The list is up to date now.", nil)
        }
        if doing == "fold" {
            return problem(foldFailed, "The simulator did not fold",
                           text.contains("timed out") ? "Its hinge did not answer. Try again, or restart the simulator if it keeps happening."
                                                      : "It did not end up as asked. Try again, or restart the simulator if it keeps happening.", restart)
        }
        if text.contains("did not stop, even when forced") {
            // A restart that could not stop it has one thing left to try from here.
            return doing == "restart" && name != nil
                ? problem(wontStop, "\(it) would not stop", "It did not shut down, even when forced. Restarting your Mac’s simulator service frees it, and shuts down every other simulator on the Mac too.", restartService)
                : problem(wontStop, "\(it) would not stop", "It did not shut down, even when forced. Quitting the Simulator app on the Mac frees it.", retry)
        }
        if errorCode == "timeout" {
            switch doing {
            case "restart" where name != nil:
                return problem(timedOut, "\(it) did not finish starting", "It took longer than five minutes, after a restart. Your Mac may be busy. If it is not, restarting your Mac’s simulator service usually frees it, and shuts down every other simulator on the Mac too.", restartService)
            case "restartService":
                return problem(timedOut, "Your Mac’s simulator service did not come back", "It was restarted and did not answer in time. Your Mac may be busy, or may need restarting itself.", retry)
            case "open", "create", "restart":
                return problem(timedOut, "\(it) did not finish starting", "It took longer than five minutes. Your Mac may be busy. Restarting it usually helps.", name == nil ? retry : restart)
            case "list":
                return problem(timedOut, "Your Mac was slow to answer", "It did not list its simulators in time. It may be busy.", retry)
            default:
                return problem(timedOut, "\(it) was slow to answer", "It did not finish in time. Your Mac may be busy.", retry)
            }
        }
        if doing == "create" && (text.contains("cannot be combined") || text.contains("a simulator's name") || text.contains("incompatible device") || text.contains("invalid runtime") || text.contains("invalid device type")) {
            return problem(cannotCreate, "That simulator can’t be made",
                           text.contains("name") ? "Its name has to be one line of at most \(MirrorSimulatorChoice.nameLimit) characters and can’t start with a hyphen."
                                                 : "That device can’t run that iOS version on your Mac. Choose another of the two.", nil)
        }
        let named = name.map { "“\($0)”" } ?? "the simulator"
        let verbs = ["list": "list its simulators", "open": "open \(named)", "create": "make the simulator",
                     "shutDown": "shut \(named) down", "delete": "delete \(named)", "restart": "restart \(named)",
                     "restartService": "restart its simulator service"]
        return problem(other, "Your Mac couldn’t \(verbs[doing] ?? "do that")", "Something went wrong on the Mac. Trying again often works.", retry)
    }

    public init(code: String, title: String, message: String, action: String? = nil, detail: String? = nil) {
        self.code = code
        self.title = title
        self.message = message
        self.action = action
        self.detail = detail
    }
}

/// Where the host has got to with the viewer's choice. `step` is `creating`, `booting`, `opening`,
/// `restarting`, `failed` or `foldFailed`; `problem` says what failed. The stream starting is what says it succeeded.
public struct MirrorSimulatorProgress: Codable, Equatable, Sendable {
    public var step: String
    public var udid: String?
    public var name: String?
    /// The Mac's own words for a failure. A viewer shows `problem` in its place when there is one;
    /// this stays for a viewer from before `problem` existed.
    public var message: String?
    /// What failed, said for the viewer, with what it can offer. Sent with `failed` and `foldFailed`.
    public var problem: MirrorProblem?
    /// What the Mac was asked for when it failed, so the viewer can do it again: see `MirrorProblem.describe`.
    public var doing: String?

    public init(step: String, udid: String? = nil, name: String? = nil, message: String? = nil, problem: MirrorProblem? = nil, doing: String? = nil) {
        self.step = step
        self.udid = udid
        self.name = name
        self.message = message
        self.problem = problem
        self.doing = doing
    }
}
