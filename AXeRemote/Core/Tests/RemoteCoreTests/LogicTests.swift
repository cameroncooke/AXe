import Foundation
import Testing
@testable import RemoteCore

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

@Suite("Keeping a service the way the switch says")
struct ReconcilerTests {
    @Test("On starts a stopped service, off stops a running one, and a host from Terminal is left alone")
    func basics() {
        var on = ServicePlan(wanted: true)
        #expect(Reconciler.decide(&on, ServiceEntry(.stopped), now: start) == .start)
        #expect(Reconciler.decide(&on, ServiceEntry(.ready, pid: 1), now: start) == .none)
        #expect(on.sawUp)

        var off = ServicePlan()
        #expect(Reconciler.decide(&off, ServiceEntry(.connected, pid: 1), now: start) == .stop)
        #expect(Reconciler.decide(&off, ServiceEntry(.stopped), now: start) == .none)
        #expect(Reconciler.decide(&off, ServiceEntry(.failed, detail: "old"), now: start) == .none)

        #expect(Reconciler.decide(&on, ServiceEntry(.external, pid: 9), now: start) == .none)
        #expect(Reconciler.decide(&off, ServiceEntry(.external, pid: 9), now: start) == .none)
    }

    @Test("A crash is retried after 3 seconds, then 10, and the third in a row leaves the service off")
    func backsOffThenGivesUp() {
        var plan = ServicePlan(wanted: true)
        let crashed = ServiceEntry(.failed, detail: "It stopped unexpectedly (9).")
        #expect(Reconciler.decide(&plan, ServiceEntry(.ready, pid: 1), now: start) == .none)

        #expect(Reconciler.decide(&plan, crashed, now: after(1)) == .retry(at: after(4)))
        #expect(Reconciler.decide(&plan, crashed, now: after(2)) == .retry(at: after(4)), "the same failure is counted once")
        #expect(plan.failures == 1)
        #expect(Reconciler.decide(&plan, crashed, now: after(4)) == .start)

        plan.began()
        #expect(Reconciler.decide(&plan, ServiceEntry(.ready, pid: 2), now: after(5)) == .none)
        #expect(Reconciler.decide(&plan, crashed, now: after(6)) == .retry(at: after(16)))
        plan.began()
        #expect(Reconciler.decide(&plan, ServiceEntry(.running, pid: 3), now: after(17)) == .none)
        #expect(Reconciler.decide(&plan, crashed, now: after(18)) == .none)
        #expect(!plan.wanted)
        #expect(plan.gaveUp == "It stopped unexpectedly (9).")
    }

    @Test("A service that stays up for a minute has its earlier failures forgotten")
    func stableRunForgives() {
        var plan = ServicePlan(wanted: true)
        Reconciler.failed(&plan, "x", now: start)
        Reconciler.failed(&plan, "x", now: start)
        plan.began()
        #expect(Reconciler.decide(&plan, ServiceEntry(.ready, pid: 1), now: after(20)) == .none)
        #expect(plan.failures == 2)
        #expect(Reconciler.decide(&plan, ServiceEntry(.ready, pid: 1), now: after(81)) == .none)
        #expect(plan.failures == 0)
    }

    @Test("A service stopped from Terminal turns its switch off instead of being started again")
    func stoppedElsewhere() {
        var plan = ServicePlan(wanted: true)
        #expect(Reconciler.decide(&plan, ServiceEntry(.ready, pid: 1), now: start) == .none)
        #expect(Reconciler.decide(&plan, ServiceEntry(.stopped), now: after(5)) == .none)
        #expect(!plan.wanted)
        #expect(plan.stoppedElsewhere)
    }

    @Test("A start that is refused waits its turn even though the status still says stopped")
    func refusedStart() {
        var plan = ServicePlan(wanted: true)
        plan.began()
        Reconciler.failed(&plan, "The bridge is not set up.", now: start)
        #expect(Reconciler.decide(&plan, ServiceEntry(.stopped), now: after(1)) == .retry(at: after(3)))
        #expect(Reconciler.decide(&plan, ServiceEntry(.stopped), now: after(3)) == .start)
    }
}

@Suite("What the menu says")
struct PresenterTests {
    private let duo = ConnectedDevice(id: "aa11", name: "iPhone Duo", simulator: "iPhone 17 Pro", path: "direct")
    private var bothOn: [ServiceKind: ServicePlan] { [.server: ServicePlan(wanted: true), .bridge: ServicePlan(wanted: true)] }

    private func menu(server: ServiceEntry, bridge: ServiceEntry = ServiceEntry(.stopped), plans: [ServiceKind: ServicePlan]? = nil,
                      setup: BridgeSetup? = nil, paired: Int? = 1, online: Bool = true, now: Date = start) -> MenuPresentation {
        Presenter.menu(.init(status: RemoteStatus(server: server, bridge: bridge), plans: plans ?? bothOn, setup: setup,
                             paired: paired, online: online, now: now))
    }

    @Test("Ready: both on, nobody connected")
    func ready() {
        let shown = menu(server: ServiceEntry(.ready, pid: 1),
                         bridge: ServiceEntry(.ready, detail: "Xcode is connected to iPhone Duo, and stays connected when it leaves this Wi-Fi.", pid: 2))
        #expect(shown.summary == "Both on")
        #expect(shown.icon == .on)
        #expect([shown.server.status, shown.server.detail] == ["Ready", "No devices connected. Open AXe Mirror on your iPhone to start."])
        #expect(shown.server.tone == .good)
        #expect(shown.bridge.status == "Connected")
        #expect(shown.bridge.detail.hasPrefix("Xcode is connected to iPhone Duo"))
    }

    @Test("In use: a device has a simulator open and Xcode is moving data")
    func working() {
        let shown = menu(server: ServiceEntry(.connected, pid: 1, devices: [duo], busy: true),
                         bridge: ServiceEntry(.ready, pid: 2, devices: [ConnectedDevice(name: "iPhone Duo")], busy: true))
        #expect(shown.summary == "In use")
        #expect(shown.icon == .working)
        #expect([shown.server.status, shown.server.detail] == ["In use", "iPhone Duo is using iPhone 17 Pro · direct connection"])
        #expect([shown.bridge.status, shown.bridge.detail] == ["In use", "Xcode is using iPhone Duo."])

        var relayed = duo
        relayed.path = "relay"
        let two = menu(server: ServiceEntry(.connected, pid: 1, devices: [ConnectedDevice(id: "x", name: "iPad Pro"), relayed], busy: true))
        #expect(two.server.detail == "iPhone Duo is using iPhone 17 Pro · through a relay · 2 devices connected")
        let idle = menu(server: ServiceEntry(.connected, pid: 1, devices: [ConnectedDevice(name: "iPhone Duo"), ConnectedDevice(name: "iPad Pro")]))
        #expect([idle.server.status, idle.server.detail] == ["Connected", "iPhone Duo and iPad Pro are connected."])
        #expect(idle.icon == .on)
    }

    @Test("Off: each row says what the service is for; a bridge with nothing paired says so")
    func off() {
        let none: [ServiceKind: ServicePlan] = [.server: ServicePlan(), .bridge: ServicePlan()]
        let shown = menu(server: ServiceEntry(.stopped), plans: none)
        #expect(shown.summary == "Both off")
        #expect(shown.icon == .off)
        #expect([shown.server.status, shown.server.detail] == ["Off", "Share this Mac's simulators and builds with AXe Mirror."])
        #expect([shown.bridge.status, shown.bridge.detail] == ["Off", "Keep Xcode connected to your iPhone away from home."])
        #expect(!shown.server.isOn)

        let unpaired = BridgeSetup(problem: .init(code: "notPaired", message: "Pair an iPhone with AXe Mirror first."))
        let needs = menu(server: ServiceEntry(.stopped), plans: none, setup: unpaired)
        #expect([needs.bridge.status, needs.bridge.detail] == ["Not set up", "Pair an iPhone with AXe Mirror to use the bridge."])
        #expect(needs.bridge.action == .setUp)
        #expect(needs.icon == .off, "a bridge nobody turned on is not something to be warned about")
    }

    @Test("Reconnecting: the Mac is offline, and the bridge is waiting for the iPhone")
    func reconnecting() {
        let shown = menu(server: ServiceEntry(.offline, detail: "This Mac is offline. It reconnects by itself.", pid: 1),
                         bridge: ServiceEntry(.waiting, detail: "Developer VPN is off on iPhone Duo. Turn it on in AXe Mirror.", pid: 2, step: "developerVPN"))
        #expect(shown.summary == "Reconnecting")
        #expect(shown.icon == .attention)
        #expect([shown.server.status, shown.server.detail] == ["Reconnecting", "This Mac is offline. It reconnects by itself."])
        #expect(shown.server.tone == .warn)
        #expect(shown.bridge.status == "Waiting for iPhone")
        #expect(shown.server.isOn && shown.bridge.isOn)

        let noNetwork = menu(server: ServiceEntry(.ready, pid: 1), online: false)
        #expect(noNetwork.server.status == "Reconnecting", "macOS saying there is no network is enough, before the host notices")
    }

    @Test("Restarting: a crash is counted down to the next try, with a button to try now")
    func restarting() {
        var plan = ServicePlan(wanted: true)
        Reconciler.failed(&plan, "It stopped unexpectedly (9).", now: start)
        let crashed = ServiceEntry(.failed, detail: "It stopped unexpectedly (9).")
        let shown = menu(server: crashed, plans: [.server: plan, .bridge: ServicePlan()], now: after(1))
        #expect(shown.summary == "Restarting")
        #expect([shown.server.status, shown.server.detail] == ["Restarting", "It stopped unexpectedly (9). Trying again in 2 seconds."])
        #expect(shown.server.action == .tryNow)
        #expect(shown.server.isOn)
        #expect(menu(server: crashed, plans: [.server: plan, .bridge: ServicePlan()], now: after(2)).server.detail.hasSuffix("in 1 second."))
    }

    @Test("Needs attention: a service left off after three failures offers Start Again and its log")
    func gaveUp() {
        var plan = ServicePlan(wanted: true)
        for _ in 0..<3 { Reconciler.failed(&plan, "It stopped unexpectedly (9).", now: start) }
        let shown = menu(server: ServiceEntry(.failed, detail: "It stopped unexpectedly (9)."), plans: [.server: plan, .bridge: ServicePlan()])
        #expect(shown.summary == "Needs attention")
        #expect(shown.icon == .attention)
        #expect(shown.server.status == "Stopped")
        #expect(shown.server.detail == "It stopped 3 times in a row, so it has been left off.")
        #expect(shown.server.action == .startAgain)
        #expect(shown.server.showsLog)
        #expect(!shown.server.isOn)
    }

    @Test("The bridge names each step of its start, and a host from Terminal cannot be switched")
    func bridgeStepsAndExternal() {
        func bridge(_ step: String) -> ServiceRow {
            menu(server: ServiceEntry(.stopped), bridge: ServiceEntry(.waiting, detail: "Do the thing.", pid: 2, step: step)).bridge
        }
        #expect(bridge("leaveNetwork").status == "Setting up")
        #expect(bridge("joinWiFi").detail == "Do the thing.")
        #expect(bridge("reconnect").status == "Needs attention")

        let external = menu(server: ServiceEntry(.external, detail: "Started in the foreground.", pid: 7),
                            plans: [.server: ServicePlan(), .bridge: ServicePlan()])
        #expect(external.server.status == "Running in Terminal")
        #expect(external.server.isOn)
        #expect(!external.server.canToggle)
        #expect(external.icon == .on)
    }

    @Test("Before the first status the rows say Checking; an axe that cannot be used says why")
    func checkingAndUnavailable() {
        let checking = Presenter.menu(.init(plans: bothOn))
        #expect(checking.summary == "Checking")
        #expect(!checking.server.canToggle)

        let old = Presenter.menu(.init(plans: bothOn, problem: .tooOld(version: nil)))
        #expect(old.summary == "Unavailable")
        #expect(old.icon == .attention)
        #expect(old.server.detail == "This copy of axe is too old for AXe Remote. Choose another copy in Settings.")
        #expect(!old.server.isOn && !old.server.canToggle)
    }

    @Test("A switch cannot be flipped again while its start or stop is on its way")
    func pendingChange() {
        let shown = Presenter.menu(.init(status: RemoteStatus(server: ServiceEntry(.stopped), bridge: ServiceEntry(.stopped)),
                                         plans: bothOn, pending: [.server: .starting]))
        #expect(shown.server.status == "Starting")
        #expect(!shown.server.canToggle)
        #expect(shown.bridge.canToggle)
    }
}

@Suite("Recent activity and reading axe")
struct ActivityAndDecodingTests {
    @Test("Activity repeated in every status is kept once, newest first, with the app's own lines among it")
    func activity() {
        var log = ActivityLog()
        let connected = ActivityItem(at: after(10), text: "iPhone Duo connected")
        log.merge([connected])
        log.merge([connected, ActivityItem(at: after(20), text: "iPhone Duo opened iPhone 17 Pro")])
        log.note("AXe Server restarted", at: after(15))
        #expect(log.items.map(\.text) == ["iPhone Duo opened iPhone 17 Pro", "AXe Server restarted", "iPhone Duo connected"])
        for index in 0..<60 { log.note("line \(index)", at: after(100 + Double(index))) }
        #expect(log.items.count == ActivityLog.limit)
        #expect(log.items.first?.text == "line 59")

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        #expect(ActivityLog.label(for: start, now: after(30), calendar: utc) == "Now")
        #expect(ActivityLog.label(for: start, now: after(300), calendar: utc) == "08:00")
    }

    @Test("The status axe prints is read whole, and a state from a newer axe does not break it")
    func decoding() throws {
        let line = #"{"axe":"2.4.0","bridge":{"state":"levitating","detail":"New."},"schema":1,"server":{"activity":[{"at":"2027-01-15T08:00:00Z","text":"iPhone Duo connected"}],"busy":true,"devices":[{"id":"aa11","name":"iPhone Duo","path":"relay","simulator":"iPhone 17 Pro"}],"pid":7,"state":"connected"}}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let status = try decoder.decode(RemoteStatus.self, from: Data(line.utf8))
        #expect(status.axe == "2.4.0")
        #expect(status.server == ServiceEntry(.connected, pid: 7, devices: [ConnectedDevice(id: "aa11", name: "iPhone Duo", simulator: "iPhone 17 Pro", path: "relay")],
                                              activity: [ActivityItem(at: start, text: "iPhone Duo connected")], busy: true))
        #expect(status.bridge.state == .unknown)
        #expect(status.bridge.isUp, "an unknown state is a running service: it must be possible to switch it off")
    }
}
