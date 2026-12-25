import Foundation

/// How patient the AXe app is with a service that will not stay up.
public struct RetryTiming: Equatable, Sendable {
    /// How long to wait before each try: the first failure, the second, and so on.
    public var delays: [TimeInterval]
    /// This many failures in a row and the service is left off.
    public var giveUpAfter: Int
    /// A service that has stayed up this long is working: earlier failures are forgotten.
    public var stableAfter: TimeInterval
    /// How long a start or stop may take to show in the status before it is taken to have failed.
    public var commandGrace: TimeInterval

    public init(delays: [TimeInterval] = [3, 10], giveUpAfter: Int = 3, stableAfter: TimeInterval = 60, commandGrace: TimeInterval = 20) {
        self.delays = delays
        self.giveUpAfter = giveUpAfter
        self.stableAfter = stableAfter
        self.commandGrace = commandGrace
    }
}

/// What the person asked for, for one service, and how keeping it that way is going.
public struct ServicePlan: Equatable, Sendable {
    /// The switch: on means the AXe app keeps the service running.
    public var wanted = false
    /// Failures in a row since it last ran well.
    public var failures = 0
    /// When the next try is due, while waiting after a failure.
    public var retryAt: Date?
    /// Set when the service was left off after too many failures: the last reason it gave.
    public var gaveUp: String?
    /// The reason for the latest failure.
    public var lastFailure: String?
    /// The service was seen running since it was last started from here.
    public var sawUp = false
    /// Since when it has been up without a break.
    public var upSince: Date?
    /// The failure now showing in the status has been counted.
    public var counted = false
    /// Somebody else stopped it, so the switch went off; shown once.
    public var stoppedElsewhere = false
    /// Somebody else started it, so the switch went on; shown once.
    public var startedElsewhere = false
    /// It has been seen stopped since the switch went off: one that runs after that was started
    /// by somebody else, and is not this app's stop still on its way.
    public var seenDown = false

    public init(wanted: Bool = false) { self.wanted = wanted }

    /// The person flipped the switch: whatever went before no longer counts.
    public mutating func set(_ on: Bool) {
        self = ServicePlan(wanted: on)
    }

    /// A start is being sent now.
    public mutating func began() {
        retryAt = nil
        sawUp = false
        upSince = nil
        counted = false
        stoppedElsewhere = false
    }
}

public enum ReconcileAction: Equatable, Sendable {
    case none
    case start
    case stop
    /// Start again at this time, unless something changes first.
    case retry(at: Date)
}

/// Decides what to do about one service: nothing, start it, stop it or wait and try again.
/// It keeps no state of its own and does nothing itself, so every case can be tested with no process.
public enum Reconciler {
    public static func decide(_ plan: inout ServicePlan, _ entry: ServiceEntry, now: Date, timing: RetryTiming = .init()) -> ReconcileAction {
        // A host started in Terminal is its owner's: it is shown, and left alone.
        if entry.state == .external { return .none }
        guard plan.wanted else {
            guard entry.isUp else {
                plan.seenDown = true
                return .none
            }
            // Off here, stopped, and now running: somebody started it on purpose (`axe remote
            // service start`). The switch follows, rather than stopping what they just started.
            guard plan.seenDown else { return .stop }
            plan.set(true)
            plan.sawUp = true
            plan.upSince = now
            plan.startedElsewhere = true
            return .none
        }

        if entry.isUp {
            plan.sawUp = true
            plan.counted = false
            plan.retryAt = nil
            if plan.upSince == nil { plan.upSince = now }
            if let since = plan.upSince, now.timeIntervalSince(since) >= timing.stableAfter { plan.failures = 0 }
            return .none
        }
        plan.upSince = nil

        if entry.state == .failed {
            if !plan.counted { failed(&plan, entry.detail, now: now, timing: timing) }
            guard plan.wanted, let retryAt = plan.retryAt else { return .none }
            return now >= retryAt ? .start : .retry(at: retryAt)
        }

        // Stopped. If it was running, somebody stopped it on purpose (`axe remote service stop`,
        // or a login that ended): the switch follows, rather than fighting them.
        if plan.sawUp {
            plan.set(false)
            plan.stoppedElsewhere = true
            // It is down now: one that runs next was started again by them, and is left running.
            plan.seenDown = true
            return .none
        }
        if let retryAt = plan.retryAt, now < retryAt { return .retry(at: retryAt) }
        return .start
    }

    /// Counts one failure, and either sets the time of the next try or gives up.
    public static func failed(_ plan: inout ServicePlan, _ reason: String?, now: Date, timing: RetryTiming = .init()) {
        plan.counted = true
        plan.failures += 1
        plan.lastFailure = reason
        plan.upSince = nil
        plan.sawUp = false
        if plan.failures >= timing.giveUpAfter {
            plan.set(false)
            plan.gaveUp = reason ?? ""
            plan.lastFailure = reason
            return
        }
        let delay = timing.delays.isEmpty ? 0 : timing.delays[min(plan.failures - 1, timing.delays.count - 1)]
        plan.retryAt = now.addingTimeInterval(delay)
    }
}
