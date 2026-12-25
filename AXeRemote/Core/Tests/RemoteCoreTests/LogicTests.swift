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
        // Started again from Terminal a moment later, as when one copy of axe is swapped for
        // another: it is left running, and not taken for this app's own stop still on its way.
        #expect(Reconciler.decide(&plan, ServiceEntry(.running, pid: 2), now: after(6)) == .none)
        #expect(plan.wanted)
        #expect(plan.startedElsewhere)
    }

    @Test("A service started from Terminal turns its switch on instead of being stopped")
    func startedElsewhere() {
        var plan = ServicePlan()
        #expect(Reconciler.decide(&plan, ServiceEntry(.stopped), now: start) == .none)
        #expect(Reconciler.decide(&plan, ServiceEntry(.ready, pid: 1), now: after(5)) == .none)
        #expect(plan.wanted)
        #expect(plan.startedElsewhere)
        // It is then kept like any other: stopped from Terminal, its switch goes off again.
        #expect(Reconciler.decide(&plan, ServiceEntry(.stopped), now: after(9)) == .none)
        #expect(!plan.wanted)
    }

    @Test("A service switched off here is stopped, however long that takes to show")
    func switchedOffIsStopped() {
        var plan = ServicePlan(wanted: true)
        #expect(Reconciler.decide(&plan, ServiceEntry(.ready, pid: 1), now: start) == .none)
        plan.set(false)
        #expect(Reconciler.decide(&plan, ServiceEntry(.ready, pid: 1), now: after(1)) == .stop)
        #expect(Reconciler.decide(&plan, ServiceEntry(.ready, pid: 1), now: after(2)) == .stop)
        #expect(!plan.wanted)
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

    @Test("Ready: on with nobody connected, then with Xcode connected")
    func ready() {
        let quiet = menu(server: ServiceEntry(.ready, pid: 1), bridge: ServiceEntry(.connected, pid: 2))
        #expect(quiet.summary == "Both on")
        #expect(quiet.icon == .on, "a bridge still connecting Xcode is not yet connected")
        let shown = menu(server: ServiceEntry(.ready, pid: 1),
                         bridge: ServiceEntry(.ready, detail: "Xcode is connected to iPhone Duo, and stays connected when it leaves this Wi-Fi.", pid: 2,
                                              title: "Connected", tone: "good"))
        #expect(shown.summary == "Connected")
        #expect(shown.icon == .connected)
        #expect([shown.server.status, shown.server.detail] == ["Ready", "No devices connected. Open AXe Mirror on your iPhone to start."])
        #expect(shown.server.tone == .good)
        #expect(shown.bridge.status == "Connected")
        #expect(shown.bridge.detail.hasPrefix("Xcode is connected to iPhone Duo"))
    }

    @Test("In use: a device has a simulator open and Xcode is moving data")
    func working() {
        let shown = menu(server: ServiceEntry(.connected, pid: 1, devices: [duo], busy: true),
                         bridge: ServiceEntry(.ready, detail: "Xcode is using iPhone Duo.", pid: 2, devices: [ConnectedDevice(name: "iPhone Duo")],
                                              busy: true, title: "In use", tone: "busy"))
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
        #expect(idle.icon == .connected)
        #expect(idle.summary == "Connected")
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

        let unpaired = BridgeSetup(problem: .init(code: "notPaired", message: "Pair an iPhone with AXe Mirror to use the bridge."))
        let needs = menu(server: ServiceEntry(.stopped), plans: none, setup: unpaired)
        #expect([needs.bridge.status, needs.bridge.detail] == ["Not set up", "Pair an iPhone with AXe Mirror to use the bridge."])
        #expect(needs.bridge.action == .setUp)
        #expect(needs.icon == .off, "a bridge nobody turned on is not something to be warned about")

        // An Xcode too old for the bridge is said as axe says it, with no set-up to offer.
        let oldXcode = BridgeSetup(problem: .init(code: "oldXcode", message: "The Wireless Bridge needs Xcode 27 or later, and Xcode 26.5 is selected on this Mac. Select a newer Xcode with xcode-select in Terminal.", setUp: false))
        let old = menu(server: ServiceEntry(.stopped), plans: none, setup: oldXcode)
        #expect([old.bridge.status, old.bridge.detail] == ["Not set up", oldXcode.problem?.message ?? ""])
        #expect(old.bridge.action == nil)

        // A device not yet seen on this Wi-Fi is looked for when the bridge is turned on: nothing to warn of.
        let unseen = BridgeSetup(problem: .init(code: "notSeen", message: "Unlock iPhone Duo on this Mac's Wi-Fi once.", clearedByLooking: true))
        #expect(menu(server: ServiceEntry(.stopped), plans: none, setup: unseen).bridge.status == "Off")
    }

    @Test("Reconnecting: the Mac is offline, and the bridge is waiting for the iPhone")
    func reconnecting() {
        let shown = menu(server: ServiceEntry(.offline, detail: "This Mac is offline. It reconnects by itself.", pid: 1),
                         bridge: ServiceEntry(.waiting, detail: "Developer VPN is off on iPhone Duo. Turn it on in AXe Mirror.", pid: 2, step: "developerVPN",
                                              title: "Waiting for iPhone", tone: "warn"))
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

    @Test("The bridge's row shows what axe says of it, and a host from Terminal cannot be switched")
    func bridgeAsAxeSaysAndExternal() {
        // The title, tone and sentence are axe's: nothing here is worked out from the step.
        let asked = menu(server: ServiceEntry(.stopped), bridge: ServiceEntry(
            .waiting, detail: "Do the thing.", pid: 2, step: "a step this app has never heard of", title: "Setting up", tone: "warn")).bridge
        #expect([asked.status, asked.detail] == ["Setting up", "Do the thing."])
        #expect(asked.tone == .warn)
        #expect(!asked.connected)
        let here = menu(server: ServiceEntry(.stopped), bridge: ServiceEntry(
            .connected, detail: "Xcode reaches iPad on this network.", pid: 2, step: "here", title: "Ready", tone: "good")).bridge
        #expect([here.status, here.detail] == ["Ready", "Xcode reaches iPad on this network."])
        #expect(here.tone == .good, "nothing is being connected, so it is not shown as busy")

        // A device Xcode has never met is paired from its own Settings: the row shows the code
        // to type there, as axe spaced it, with axe's words beside it.
        let code = menu(server: ServiceEntry(.stopped), bridge: ServiceEntry(
            .waiting, detail: "Pairing code: 012 345. Type it on iPad Pro.", pid: 2, step: "pairXcode",
            forDevice: ConnectedDevice(name: "iPad Pro"),
            xcodePairing: .init(code: "012345", shown: "012 345", prompt: "Type it on iPad Pro to pair it with Xcode."),
            title: "Enter the code", tone: "warn")).bridge
        #expect([code.status, code.code, code.detail] == ["Enter the code", "012 345", "Type it on iPad Pro to pair it with Xcode."])

        // An axe that gives no title is still shown as running, and not guessed at.
        let bare = menu(server: ServiceEntry(.stopped), bridge: ServiceEntry(.waiting, detail: "Do the thing.", pid: 2, step: "pairXcode")).bridge
        #expect([bare.status, bare.detail, bare.code] == ["Running", "Do the thing.", nil])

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
        #expect(old.server.detail == "This copy of axe is too old for the AXe app. Choose another copy in Settings.")
        #expect(!old.server.isOn && !old.server.canToggle)
    }

    @Test("With no valid Xcode selected the menu says so, a wanted service waits, and one already up is shown as it is")
    func needsXcode() {
        let shown = Presenter.menu(.init(status: RemoteStatus(server: ServiceEntry(.stopped), bridge: ServiceEntry(.stopped), xcodeSelected: false),
                                         plans: [.server: ServicePlan(wanted: true), .bridge: ServicePlan()]))
        #expect(shown.summary == "Needs Xcode")
        #expect(shown.icon == .attention)
        #expect(shown.needsXcode)
        #expect(shown.server.status == "Needs Xcode")
        #expect(shown.server.detail == "It starts once an Xcode is selected.")
        #expect(shown.server.isOn && shown.server.canToggle)
        #expect(shown.bridge.status == "Off")

        let up = Presenter.menu(.init(status: RemoteStatus(server: ServiceEntry(.ready, pid: 1), bridge: ServiceEntry(.stopped), xcodeSelected: false),
                                      plans: [.server: ServicePlan(wanted: true)]))
        #expect(up.server.status == "Ready")
        let fine = Presenter.menu(.init(status: RemoteStatus(server: ServiceEntry(.stopped), bridge: ServiceEntry(.stopped)), plans: [:]))
        #expect(!fine.needsXcode)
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

@Suite("Keys for a simulator on another Mac")
struct KeyTrackerTests {
    @Test("A key goes down once however long it is held, and comes up once")
    func downOnce() {
        var keys = KeyTracker()
        #expect(keys.keyDown(code: 0x00) == [KeyChange(usage: 4, isDown: true)])
        #expect(keys.keyDown(code: 0x00, isRepeat: true).isEmpty)
        #expect(keys.keyDown(code: 0x00).isEmpty)
        #expect(keys.keyUp(code: 0x00) == [KeyChange(usage: 4, isDown: false)])
        #expect(keys.keyUp(code: 0x00).isEmpty)
    }

    @Test("Each Shift key is followed on its own, and both come up when Shift is off")
    func modifiers() {
        var keys = KeyTracker()
        func change(_ code: UInt16, shift: Bool) -> [KeyChange] {
            keys.modifierChanged(code: code, shift: shift, control: false, option: false, command: false, capsLock: false)
        }
        #expect(change(0x38, shift: true) == [KeyChange(usage: 225, isDown: true)])
        #expect(change(0x3C, shift: true) == [KeyChange(usage: 229, isDown: true)])
        #expect(change(0x38, shift: true) == [KeyChange(usage: 225, isDown: false)], "One Shift lifted while the other is held")
        #expect(change(0x3C, shift: false) == [KeyChange(usage: 229, isDown: false)])
        #expect(change(0x38, shift: false).isEmpty, "A release that was missed is not sent twice")
    }

    @Test("Losing the keyboard lifts every key still down")
    func releaseAll() {
        var keys = KeyTracker()
        _ = keys.modifierChanged(code: 0x37, shift: false, control: false, option: false, command: true, capsLock: false)
        _ = keys.keyDown(code: 0x09)
        #expect(keys.releaseAll() == [KeyChange(usage: 25, isDown: false), KeyChange(usage: 227, isDown: false)])
        #expect(keys.releaseAll().isEmpty)
    }

    @Test("Caps Lock is pressed and released for each change, and keys iOS has no use for are left out")
    func oddKeys() {
        var keys = KeyTracker()
        #expect(keys.modifierChanged(code: 0x39, shift: false, control: false, option: false, command: false, capsLock: true)
                == [KeyChange(usage: 57, isDown: true), KeyChange(usage: 57, isDown: false)])
        #expect(keys.keyDown(code: 0x3F).isEmpty, "The fn key")
        #expect(KeyTracker.usage(forKeyCode: 0x24) == 40 && KeyTracker.usage(forKeyCode: 0x31) == 44 && KeyTracker.usage(forKeyCode: 0x33) == 42)
    }
}

@Suite("A device nearby asking to pair")
struct PairRequestTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func request(_ name: String = "Sam's iPad", ago: TimeInterval) -> PairRequest {
        PairRequest(name: name, at: now.addingTimeInterval(-ago))
    }

    @Test("A request made a moment ago is shown, once")
    func shownOnce() {
        let asked = request(ago: 1)
        #expect(PairRequest.toShow(asked, after: nil, now: now) == asked)
        #expect(PairRequest.toShow(asked, after: asked, now: now) == nil, "The status repeats what it last said")
        let again = request(ago: 0)
        #expect(PairRequest.toShow(again, after: asked, now: now) == again, "Asking again is a new request")
    }

    @Test("A request from before the app opened, or long ago, opens nothing")
    func stale() {
        #expect(PairRequest.toShow(request(ago: 3600), after: nil, now: now) == nil)
        #expect(PairRequest.toShow(nil, after: nil, now: now) == nil)
        #expect(PairRequest.toShow(request(ago: 30), after: request(ago: 2), now: now) == nil, "Older than the one already shown")
    }

    @Test("The status with a request in it is read")
    func decoded() throws {
        let line = #"{"axe":"2.2.0","schema":1,"bridge":{"state":"stopped"},"server":{"state":"ready","pid":7,"pairRequest":{"name":"Sam's iPad","at":"2027-01-15T08:00:00Z"}}}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let status = try decoder.decode(RemoteStatus.self, from: Data(line.utf8))
        #expect(status.server.pairRequest == PairRequest(name: "Sam's iPad", at: Date(timeIntervalSince1970: 1_800_000_000)))
        // As axe writes a first-time pairing under way, and a set-up that needs nothing on this network.
        let pairing = #"{"axe":"2.4.0","schema":1,"server":{"state":"stopped"},"bridge":{"state":"waiting","step":"pairXcode","pid":9,"forDevice":{"id":"aa","name":"iPad Pro"},"xcodePairing":{"code":"012345"}}}"#
        #expect(try decoder.decode(RemoteStatus.self, from: Data(pairing.utf8)).bridge.xcodePairing == .init(code: "012345"))
        let found = #"{"available":true,"canPair":true,"overVPN":true,"paired":[{"id":"aa","name":"iPad Pro","bridgeID":"bb"}],"phone":{"id":"aa","name":"iPad Pro","bridgeID":"bb"},"seen":false,"xcodeDevices":[]}"#
        let setup = try decoder.decode(BridgeSetup.self, from: Data(found.utf8))
        #expect(setup.overVPN == true && setup.problem == nil && setup.xcodeDevice == nil)
    }
}
