import Foundation
import Testing
@testable import AXe

/// `axe remote status` is what the AXe app shows, so what a host's events turn into is the
/// contract between the two. These tests feed the report the lines the hosts really print.
@Suite("Remote service report")
struct RemoteServiceReportTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func report(_ service: RemoteServices.Service, label: String? = nil) -> RemoteServiceReport {
        RemoteServiceReport(service: service, pid: 42, label: label)
    }

    /// Feeds one event a second, so that nothing is taken for a repeat.
    private func feed(_ report: inout RemoteServiceReport, _ lines: String..., from offset: TimeInterval = 0) {
        for (index, line) in lines.enumerated() {
            report.consume(Data(line.utf8), at: start.addingTimeInterval(offset + Double(index)))
        }
    }

    private let duo = #""viewer":"aa11","viewerName":"iPhone Duo""#

    @Test("A device nearby that asks for a pairing code is in the status for the app to show one, and pairs nothing")
    func pairRequest() {
        var server = report(.server)
        feed(&server, #"{"event":"endpoint","hostID":"ffee"}"#, #"{"event":"ready","relay":"https://eu1.relay.axe-cli.com/"}"#)
        #expect(server.entry.pairRequest == nil)
        feed(&server, #"{"event":"pairRequest","name":"Sam's iPad"}"#, from: 10)
        #expect(server.entry.pairRequest == .init(name: "Sam's iPad", at: start.addingTimeInterval(10)))
        #expect(server.entry.state == "ready")
        #expect(server.entry.devices == nil, "Asking connects nothing")
        #expect(server.entry.activity?.map(\.text) == ["Sam's iPad asked to pair"])
        // Asking again is a new request, which the app tells from the last by its time.
        feed(&server, #"{"event":"pairRequest","name":"Sam's iPad"}"#, from: 30)
        #expect(server.entry.pairRequest?.at == start.addingTimeInterval(30))
    }

    @Test("The server goes from starting to ready, and says who is connected and what they have open")
    func serverSession() {
        var server = report(.server)
        #expect(server.entry.state == "starting")
        feed(&server, #"{"event":"relays","relays":"https://eu1.relay.axe-cli.com","source":"published list"}"#,
             #"{"event":"endpoint","hostID":"ffee"}"#)
        #expect(server.entry.state == "running")
        feed(&server, #"{"event":"ready","relay":"https://eu1.relay.axe-cli.com/"}"#)
        #expect(server.entry == RemoteServices.Entry("ready", pid: 42))

        feed(&server, #"{"event":"viewerConnected",\#(duo)}"#, from: 10)
        #expect(server.entry.state == "connected")
        #expect(server.entry.busy == nil)
        #expect(server.entry.devices == [.init(id: "aa11", name: "iPhone Duo")])

        feed(&server, #"{"event":"simulatorSelected","udid":"ABC","name":"iPhone 17 Pro",\#(duo)}"#,
             #"{"event":"streaming","width":"1206","height":"2622",\#(duo)}"#,
             #"{"event":"path","kind":"direct",\#(duo)}"#,
             #"{"event":"installRequested","bundleID":"com.example.weather","name":"Weather","version":"1.4","build":"12",\#(duo)}"#,
             #"{"event":"bridgeWanted",\#(duo)}"#, from: 20)
        #expect(server.entry.busy == true)
        #expect(server.entry.devices == [.init(id: "aa11", name: "iPhone Duo", simulator: "iPhone 17 Pro", path: "direct")])
        #expect(server.entry.activity?.map(\.text) == ["iPhone Duo connected", "iPhone Duo opened iPhone 17 Pro", "iPhone Duo is installing Weather 1.4 (12)",
                                                        "iPhone Duo asked for the Wireless Bridge, which is off"])
        #expect(server.entry.activity?.first?.at == start.addingTimeInterval(10))

        feed(&server, #"{"event":"simulatorReleased","udid":"ABC",\#(duo)}"#, #"{"event":"viewerDisconnected",\#(duo)}"#, from: 30)
        #expect(server.entry.state == "ready")
        #expect(server.entry.devices == nil)
        #expect(server.entry.busy == nil)
        #expect(server.entry.activity?.last?.text == "iPhone Duo disconnected")
    }

    @Test("A Mac that loses its network is offline, and ready again when it is back")
    func serverOffline() {
        var server = report(.server)
        feed(&server, #"{"event":"endpoint","hostID":"ffee"}"#, #"{"event":"ready","relay":"https://r/"}"#, #"{"event":"homeRelay","url":""}"#)
        #expect(server.entry.state == "offline")
        #expect(server.entry.detail == "This Mac is offline. It reconnects by itself.")
        feed(&server, #"{"event":"homeRelay","url":"https://r/"}"#, from: 100)
        #expect(server.entry.state == "ready")
        #expect(server.entry.activity?.map(\.text) == ["This Mac went offline", "This Mac is back online"])
    }

    @Test("A relay that never answers is said while the server is still starting")
    func serverNoRelay() {
        var server = report(.server)
        feed(&server, #"{"event":"endpoint","hostID":"ffee"}"#, #"{"event":"warning","code":"relayUnreachable","message":"No relay has answered in 20 seconds"}"#)
        #expect(server.entry.state == "offline")
        feed(&server, #"{"event":"ready","relay":"https://r/"}"#, from: 5)
        #expect(server.entry.state == "ready")
    }

    @Test("A host that stops by itself is failed, with its own reason when it gave one")
    func exits() {
        var server = report(.server)
        #expect(server.exited(1).state == "failed")
        #expect(server.exited(1).detail?.hasPrefix("It could not start (1).") == true)
        feed(&server, #"{"event":"endpoint","hostID":"ffee"}"#, #"{"event":"ready","relay":"https://r/"}"#)
        #expect(server.exited(9) == RemoteServices.Entry("failed", "It stopped unexpectedly (9)."))
        feed(&server, #"{"event":"error","message":"The host stopped listening for viewers: its endpoint closed."}"#)
        #expect(server.exited(1) == RemoteServices.Entry("failed", "The host stopped listening for viewers: its endpoint closed."))
    }

    @Test("The same thing within a minute is said once, and only the last twelve lines are kept")
    func activityIsBounded() {
        var server = report(.server)
        feed(&server, #"{"event":"endpoint","hostID":"ffee"}"#, #"{"event":"ready","relay":"https://r/"}"#)
        for second in 0..<5 { feed(&server, #"{"event":"refused","viewer":"bb22","reason":"not paired"}"#, from: Double(second)) }
        #expect(server.entry.activity?.count == 1)
        feed(&server, #"{"event":"refused","viewer":"bb22","reason":"not paired"}"#, from: 200)
        #expect(server.entry.activity?.count == 2)
        for index in 0..<30 {
            feed(&server, #"{"event":"viewerConnected","viewer":"c\#(index)","viewerName":"iPad \#(index)"}"#, from: 300 + Double(index))
        }
        #expect(server.entry.activity?.count == RemoteServiceReport.activityLimit)
        #expect(server.entry.activity?.last?.text == "iPad 29 connected")
    }

    @Test("A bridge already in front of the device moves Xcode onto the VPN with no steps to take")
    func bridgeMove() {
        var bridge = report(.bridge, label: "iPhone Duo")
        func at(_ line: String, _ offset: TimeInterval) -> RemoteServices.Entry {
            feed(&bridge, line, from: offset)
            return bridge.entry
        }
        _ = at(#"{"event":"vpn-online","detail":"https://eu1.relay.axe-cli.com/"}"#, 0)
        #expect(at(#"{"event":"front","state":"advertising","port":49151}"#, 1).step == "developerVPN", "the bridge at home is not a step")
        _ = at(#"{"event":"vpn-connected","detail":"/private/tmp/axe-vpn-1/agent.sock"}"#, 2)
        var entry = at(#"{"event":"moving"}"#, 3)
        #expect([entry.state, entry.step] == ["connected", "moving"])
        entry = at(#"{"event":"forwarding","channel":"tunnel","port":58442,"via":"agent"}"#, 4)
        #expect([entry.state, entry.step] == ["connected", "moving"])
        entry = at(#"{"event":"ready","port":58442,"received":4096}"#, 5)
        #expect([entry.state, entry.step] == ["ready", "moved"])
        // The same session falling back to the steps says so, and ends as the steps do.
        entry = at(#"{"event":"waiting-for-local-disconnect","udid":"00008160-001844641E280036"}"#, 6)
        #expect([entry.state, entry.step] == ["waiting", "leaveNetwork"])
        entry = at(#"{"event":"ready","port":58442,"received":9000}"#, 7)
        #expect([entry.state, entry.step] == ["ready", nil])
    }

    @Test("Xcode connects by itself on the network the device is on, and a step is named only on evidence")
    func bridgeAutomatic() {
        var bridge = report(.bridge, label: "iPad")
        func at(_ line: String, _ offset: TimeInterval) -> RemoteServices.Entry {
            feed(&bridge, line, from: offset)
            return bridge.entry
        }
        _ = at(#"{"event":"vpn-online","detail":"https://eu1.relay.axe-cli.com/"}"#, 0)
        _ = at(#"{"event":"vpn-connected","detail":"/private/tmp/axe-vpn-1/agent.sock"}"#, 1)
        // On a hotspot: Xcode waits at the bridge, the device answers, nothing is asked.
        var entry = at(#"{"event":"connecting"}"#, 2)
        #expect([entry.state, entry.step] == ["connected", "xcode"])
        #expect(entry.detail == "Connecting Xcode to iPad.")
        entry = at(#"{"event":"ready","port":58450,"received":27069}"#, 3)
        #expect([entry.state, entry.step] == ["ready", "moved"], "nothing was asked, so no steps are listed")

        // On mobile data alone the device refuses Xcode: any Wi-Fi, not this Mac's.
        _ = at(#"{"event":"vpn-connected","detail":"/private/tmp/axe-vpn-2/agent.sock"}"#, 10)
        entry = at(#"{"event":"needs-wifi"}"#, 11)
        #expect([entry.state, entry.step] == ["waiting", "joinWiFi"])
        #expect(entry.detail?.contains("any Wi-Fi network") == true)
        #expect(entry.detail?.contains("this Mac's network") == false)
        entry = at(#"{"event":"connecting"}"#, 12)
        #expect([entry.state, entry.step] == ["connected", "xcode"])
        entry = at(#"{"event":"ready","port":58451,"received":900}"#, 13)
        #expect([entry.state, entry.step] == ["ready", nil], "a step was taken, so the list says so")

        // Not known why it does not answer: said as that, with no instruction when the device is on Wi-Fi.
        _ = at(#"{"event":"vpn-connected","detail":"/private/tmp/axe-vpn-3/agent.sock"}"#, 20)
        entry = at(#"{"event":"not-answering","path":"wifi"}"#, 21)
        #expect([entry.state, entry.step] == ["connected", "xcode"])
        #expect(entry.detail == "iPad is not answering Xcode yet. Still trying.")
        // A cable is named as a cable.
        entry = at(#"{"event":"waiting-for-local-disconnect","udid":"00008103-001E455634F0801E","path":"usb"}"#, 22)
        #expect([entry.state, entry.step] == ["waiting", "unplug"])
        entry = at(#"{"event":"waiting-for-local-disconnect","udid":"00008103-001E455634F0801E","path":"wifi"}"#, 23)
        #expect([entry.state, entry.step] == ["waiting", "leaveNetwork"])

        // A device with no mobile data that Xcode already reaches here is asked nothing.
        entry = at(#"{"event":"direct"}"#, 24)
        #expect([entry.state, entry.step] == ["connected", "here"])
        #expect(entry.detail?.contains("Wi-Fi off") == false)

        // While the VPN reconnects, nothing proven before the gap counts; after it, only a new proof does.
        _ = at(#"{"event":"ready","port":58451,"received":1200}"#, 30)
        entry = at(#"{"event":"vpn-reconnecting","detail":""}"#, 31)
        #expect([entry.state, entry.step] == ["waiting", "checking"])
        entry = at(#"{"event":"ready","port":58451,"received":1300}"#, 32)
        #expect(entry.state == "waiting", "a read from before the gap is not proof")
        entry = at(#"{"event":"connecting"}"#, 33)
        #expect(entry.state == "waiting")
        entry = at(#"{"event":"vpn-resumed","detail":""}"#, 34)
        #expect([entry.state, entry.step] == ["connected", "checking"])
        entry = at(#"{"event":"ready","port":58451,"received":2000}"#, 35)
        #expect(entry.state == "ready")
    }

    @Test("The bridge's status names the device it was started for, whatever it is doing")
    func bridgeDevice() {
        var bridge = RemoteServiceReport(service: .bridge, pid: 7, label: "iPad", target: "cc33")
        #expect(bridge.entry.forDevice == .init(id: "cc33", name: "iPad"))
        feed(&bridge, #"{"event":"vpn-online","detail":"https://eu1.relay.axe-cli.com/"}"#, from: 0)
        #expect(bridge.entry.forDevice?.name == "iPad")
        #expect(report(.server).entry.forDevice == nil)
    }

    @Test("A bridge that stopped and started again no longer says it stopped")
    func bridgeRestart() {
        var bridge = report(.bridge, label: "iPhone Duo")
        func at(_ line: String, _ offset: TimeInterval) -> RemoteServices.Entry {
            feed(&bridge, line, from: offset)
            return bridge.entry
        }
        _ = at(#"{"event":"vpn-online","detail":"https://eu1.relay.axe-cli.com/"}"#, 0)
        #expect(at(#"{"event":"error","reason":"address already in use"}"#, 1).state == "failed")
        #expect(at(#"{"event":"front-stopped","code":1,"action":"Starting again."}"#, 2).state == "failed")
        var entry = at(#"{"event":"front","state":"advertising","port":49151}"#, 3)
        #expect([entry.state, entry.step] == ["waiting", "developerVPN"])
        // With the VPN on, the bridge checks the device again and says so.
        _ = at(#"{"event":"vpn-connected","detail":"/private/tmp/axe-vpn-1/agent.sock"}"#, 4)
        _ = at(#"{"event":"error","reason":"address already in use"}"#, 5)
        entry = at(#"{"event":"front","state":"advertising","port":49151}"#, 6)
        #expect([entry.state, entry.step] == ["connected", "checking"])
        // A Mac between networks is waiting, not failed, and says so until it has one.
        entry = at(#"{"event":"front","state":"network-changed"}"#, 7)
        #expect(entry.state == "connected")
        entry = at(#"{"event":"front","state":"no-network"}"#, 8)
        #expect([entry.state, entry.step] == ["waiting", "network"])
        entry = at(#"{"event":"front","state":"advertising","port":49151,"network":"en0"}"#, 9)
        #expect([entry.state, entry.step] == ["connected", "checking"])
    }

    @Test("The bridge names each step a person has to take, then says Xcode is connected")
    func bridgeStart() {
        var bridge = report(.bridge, label: "iPhone Duo")
        func at(_ line: String, _ offset: TimeInterval) -> RemoteServices.Entry {
            feed(&bridge, line, from: offset)
            return bridge.entry
        }
        #expect(at(#"{"event":"vpn-mac","detail":"ab12"}"#, 0).state == "running")
        var entry = at(#"{"event":"vpn-online","detail":"https://eu1.relay.axe-cli.com/"}"#, 1)
        #expect([entry.state, entry.step] == ["waiting", "developerVPN"])
        entry = at(#"{"event":"vpn-connected","detail":"/private/tmp/axe-vpn-1/agent.sock"}"#, 2)
        #expect([entry.state, entry.step] == ["connected", "checking"])
        #expect(entry.devices?.map(\.name) == ["iPhone Duo"])
        entry = at(#"{"event":"waiting-for-local-disconnect","udid":"00008160-001844641E280036"}"#, 3)
        #expect([entry.state, entry.step] == ["waiting", "leaveNetwork"])
        entry = at(#"{"event":"waiting-for-wifi","port":49152}"#, 4)
        #expect([entry.state, entry.step] == ["waiting", "xcode"])
        entry = at(#"{"event":"waiting"}"#, 5)
        #expect([entry.state, entry.step] == ["waiting", "xcode"], "waiting for Xcode must not hide what the person was asked to do")
        entry = at(#"{"event":"ready","port":49153,"received":4096,"passcodeRequired":true,"unlockedSinceBoot":true}"#, 9)
        #expect([entry.state, entry.step] == ["ready", nil])
        #expect(entry.busy == nil)
        entry = at(#"{"event":"traffic","busy":true}"#, 10)
        #expect(entry.busy == true)
        #expect(entry.detail == "Xcode is using iPhone Duo.")
        #expect(at(#"{"event":"traffic","busy":false}"#, 20).busy == nil)
        #expect(at(#"{"event":"ready","port":49153,"received":9000}"#, 30).activity?.map(\.text)
                == ["iPhone Duo turned on Developer VPN", "Xcode connected to iPhone Duo", "Xcode is using iPhone Duo"])
        entry = at(#"{"event":"vpn-disconnected","detail":""}"#, 40)
        #expect([entry.state, entry.step] == ["waiting", "developerVPN"])
        #expect(entry.devices == nil)
        #expect(entry.activity?.last?.text == "The link to iPhone Duo dropped")
    }

    @Test("The bridge's title and tone are said here, for a menu to show as given")
    func bridgeTitles() {
        func titled(_ state: String, _ step: String? = nil, busy: Bool = false, code: Bool = false) -> [String?] {
            var entry = RemoteServices.Entry(state, pid: 2)
            entry.step = step
            entry.busy = busy ? true : nil
            entry.xcodePairing = code ? .init(code: "012345", device: "iPad Pro") : nil
            let shown = entry.titled()
            return [shown.title, shown.tone]
        }
        #expect(titled("starting") == ["Starting", "busy"])
        #expect(titled("running") == ["Starting", "busy"])
        #expect(titled("waiting", "developerVPN") == ["Waiting for iPhone", "warn"])
        #expect(titled("waiting", "leaveNetwork") == ["Setting up", "warn"])
        #expect(titled("waiting", "joinWiFi") == ["Setting up", "warn"])
        #expect(titled("waiting", "reconnect") == ["Needs attention", "warn"])
        #expect(titled("waiting", "pairUnavailable") == ["Needs attention", "warn"])
        // Done on the device, in Settings: the code it asks for is made here.
        #expect(titled("waiting", "pairXcode") == ["Pair in Settings", "warn"])
        #expect(titled("waiting", "pairXcode", code: true) == ["Enter the code", "warn"])
        #expect(titled("connected", "xcode") == ["Connecting", "busy"])
        #expect(titled("connected", "here") == ["Ready", "good"], "nothing is being connected, so it is not busy")
        #expect(titled("ready") == ["Connected", "good"])
        #expect(titled("ready", busy: true) == ["In use", "busy"])
        #expect(titled("failed") == ["Needs attention", "warn"])
        // Stopped, or started outside service control: whoever shows it says so itself.
        #expect(titled("stopped") == [nil, nil])
        #expect(titled("external") == [nil, nil])

        // A code is carried as a person reads it, with what to say beside it.
        let pairing = RemoteServices.XcodePairing(code: "012345", device: "iPad Pro")
        #expect([pairing.shown, pairing.prompt] == ["012 345", "Type it on iPad Pro to pair it with Xcode."])
    }

    @Test("A bridge that stops with an error says so; a revoked pairing fails")
    func bridgeFailures() {
        var bridge = report(.bridge, label: "iPhone Duo")
        feed(&bridge, #"{"event":"vpn-mac","detail":"ab12"}"#, #"{"event":"vpn-connected","detail":"/s"}"#,
             #"{"event":"error","reason":"operation timed out"}"#)
        #expect([bridge.entry.state, bridge.entry.detail] == ["failed", "The bridge to iPhone Duo stopped."])
        feed(&bridge, #"{"event":"vpn-revoked"}"#, from: 9)
        #expect(bridge.exited(0) == RemoteServices.Entry("failed", "iPhone Duo is no longer paired."))
    }

    @Test("A device Xcode has never met is paired from its own Settings, and the status carries the code to type there")
    func bridgePairing() {
        var bridge = report(.bridge, label: "iPad Pro")
        func at(_ line: String, _ offset: TimeInterval) -> RemoteServices.Entry {
            feed(&bridge, line, from: offset)
            return bridge.entry
        }
        _ = at(#"{"event":"vpn-mac","detail":"aa"}"#, 0)
        #expect(at(#"{"event":"vpn-online","detail":"relay"}"#, 1).step == "developerVPN")
        #expect(at(#"{"event":"vpn-connected","detail":"/private/tmp/x/agent.sock"}"#, 2).detail == "Checking iPad Pro.")
        var entry = at(#"{"event":"pairing","state":"offered"}"#, 12)
        #expect(entry.state == "waiting")
        #expect(entry.step == "pairXcode")
        #expect(entry.detail == "Xcode on this Mac does not know iPad Pro yet. On iPad Pro, open Settings › Privacy & Security › Developer Mode and tap this Mac under Other Devices.")
        #expect(entry.xcodePairing == nil)
        // What the bridge says of itself while it waits does not take the step's place.
        #expect(at(#"{"event":"front","state":"advertising"}"#, 13).step == "pairXcode")
        #expect(at(#"{"event":"waiting"}"#, 14).step == "pairXcode")

        // A code keeps its leading zero, whatever a writer of JSON makes of digits.
        entry = at(#"{"event":"pairing","state":"code","code":"012345","name":"Somebody's iPad"}"#, 40)
        #expect(entry.xcodePairing == .init(code: "012345", device: "iPad Pro"))
        #expect(entry.step == "pairXcode")
        #expect(entry.detail == "Pairing code: 012 345. Type it on iPad Pro.")
        #expect(entry.activity?.last?.text == "iPad Pro asked to pair with Xcode")
        // The device's own name is its owner's, and is not written to the status.
        #expect(!String(decoding: try! RemoteServices.encoder.encode(entry), as: UTF8.self).contains("Somebody"))

        entry = at(#"{"event":"pairing","state":"failed"}"#, 50)
        #expect(entry.xcodePairing == nil)
        #expect(entry.detail == "The pairing did not finish. On iPad Pro, tap this Mac again in Settings › Privacy & Security › Developer Mode.")
        // Offered again, the reason for it stays.
        #expect(at(#"{"event":"pairing","state":"offered"}"#, 52).detail?.hasPrefix("The pairing did not finish.") == true)

        #expect(at(#"{"event":"pairing","state":"code","code":"654321"}"#, 60).xcodePairing?.code == "654321")
        entry = at(#"{"event":"pairing","state":"paired"}"#, 70)
        #expect(entry.xcodePairing == nil)
        #expect(entry.state == "connected")
        #expect(entry.step == "checking")
        #expect(entry.activity?.last?.text == "iPad Pro was paired with Xcode")
        entry = at(#"{"event":"ready"}"#, 80)
        #expect(entry.state == "ready")
        #expect(entry.detail == "Xcode is connected to iPad Pro through Developer VPN.")
    }

    @Test("The status says whether Xcode knows the device, and never that it is connecting before that is known")
    func bridgeSaysWhetherXcodeKnowsTheDevice() {
        var bridge = report(.bridge, label: "iPhone")
        func at(_ line: String, _ offset: TimeInterval) -> RemoteServices.Entry {
            feed(&bridge, line, from: offset)
            return bridge.entry
        }
        _ = at(#"{"event":"vpn-online","detail":"relay"}"#, 0)
        #expect(at(#"{"event":"vpn-connected","detail":"/private/tmp/x/agent.sock"}"#, 1).xcodeState == nil)
        // Found over its VPN: until the Mac knows, it is checking, not connecting.
        #expect(at(#"{"event":"vpn-device-record"}"#, 2).xcodeState == "unknown")
        var entry = at(#"{"event":"connecting"}"#, 3)
        #expect(entry.step == "checking")
        #expect(entry.detail == "Checking whether Xcode on this Mac knows iPhone.")
        #expect(at(#"{"event":"front","state":"advertising"}"#, 4).detail == "Checking whether Xcode on this Mac knows iPhone.")
        #expect(at(#"{"event":"pairing","state":"offered"}"#, 10).xcodeState == "notPaired")
        #expect(at(#"{"event":"pairing","state":"code","code":"123456","name":"Somebody’s iPhone"}"#, 20).xcodeState == "pairing")
        // A try that failed stays said when the Mac is listed again, until the next one.
        #expect(at(#"{"event":"pairing","state":"failed"}"#, 30).xcodeState == "pairFailed")
        #expect(at(#"{"event":"pairing","state":"offered"}"#, 31).xcodeState == "pairFailed")
        #expect(at(#"{"event":"pairing","state":"code","code":"654321"}"#, 40).xcodeState == "pairing")
        entry = at(#"{"event":"pairing","state":"paired"}"#, 45)
        #expect(entry.xcodeState == "paired")
        // Paired, the same words mean what they say.
        #expect(at(#"{"event":"connecting"}"#, 46).detail == "Connecting Xcode to iPhone.")
        #expect(at(#"{"event":"ready"}"#, 50).xcodeState == "paired")

        // A device Xcode already trusts is recognised and never said to be unpaired.
        var known = report(.bridge, label: "iPad")
        feed(&known, #"{"event":"vpn-connected","detail":"/private/tmp/x/agent.sock"}"#, from: 0)
        feed(&known, #"{"event":"vpn-device-record"}"#, from: 1)
        feed(&known, #"{"event":"pairing","state":"settled"}"#, from: 2)
        #expect(known.entry.xcodeState == "paired")
        feed(&known, #"{"event":"connecting"}"#, from: 3)
        #expect(known.entry.detail == "Connecting Xcode to iPad.")

        // A bridge started for a device Xcode knows has nothing to find out, and says nothing.
        var saved = report(.bridge, label: "iPad")
        feed(&saved, #"{"event":"vpn-connected","detail":"/private/tmp/x/agent.sock"}"#, from: 0)
        feed(&saved, #"{"event":"connecting"}"#, from: 1)
        #expect(saved.entry.xcodeState == nil)
        #expect(saved.entry.detail == "Connecting Xcode to iPad.")
    }

    @Test("A code is never left in the status once its pairing is over, however it ended")
    func bridgePairingCodeIsCleared() {
        for ending in [#"{"event":"pairing","state":"paired"}"#, #"{"event":"pairing","state":"failed"}"#,
                       #"{"event":"pairing","state":"withdrawn"}"#, #"{"event":"pairing","state":"settled"}"#,
                       #"{"event":"pairing","state":"offered"}"#, #"{"event":"pairing","state":"unavailable","reason":"No."}"#,
                       #"{"event":"vpn-disconnected","detail":""}"#] {
            var bridge = report(.bridge, label: "iPad Pro")
            feed(&bridge, #"{"event":"vpn-connected","detail":"s"}"#, #"{"event":"pairing","state":"offered"}"#,
                 #"{"event":"pairing","state":"code","code":"123456"}"#)
            #expect(bridge.entry.xcodePairing != nil)
            feed(&bridge, ending, from: 5)
            #expect(bridge.entry.xcodePairing == nil, "\(ending)")
        }
        // Something that is not a code is not shown as one.
        for code in [#""12ab56""#, #""""#, "123456", #""123""#] {
            var bridge = report(.bridge, label: "iPad Pro")
            feed(&bridge, #"{"event":"vpn-connected","detail":"s"}"#, #"{"event":"pairing","state":"code","code":\#(code)}"#)
            #expect(bridge.entry.xcodePairing == nil, "\(code)")
        }
    }

    @Test("A Mac that cannot pair from afar says so and what to do; a device Xcode trusts is asked nothing")
    func bridgePairingOtherEndings() {
        var bridge = report(.bridge, label: "iPad Pro")
        feed(&bridge, #"{"event":"vpn-connected","detail":"s"}"#,
             #"{"event":"pairing","state":"unavailable","reason":"Apple's pairing service would not listen. First-time pairing needs Xcode 27 or later on this Mac."}"#)
        #expect(bridge.entry.step == "pairUnavailable")
        #expect(bridge.entry.detail == "Xcode on this Mac does not know iPad Pro, and this Mac cannot pair with it from here. Apple's pairing service would not listen. First-time pairing needs Xcode 27 or later on this Mac. Or connect iPad Pro to this Mac with a cable once and trust it.")

        // Nobody paired for as long as the Mac was offered: said, with how to try again.
        bridge = report(.bridge, label: "iPad Pro")
        feed(&bridge, #"{"event":"vpn-connected","detail":"s"}"#, #"{"event":"pairing","state":"offered"}"#,
             #"{"event":"pairing","state":"withdrawn"}"#)
        #expect(bridge.entry.step == "reconnect")
        #expect(bridge.entry.detail == "iPad Pro was not paired with Xcode. Turn Developer VPN off and on again in AXe Mirror to try again.")

        // The Mac was offered for a moment to a device Xcode turned out to know.
        bridge = report(.bridge, label: "iPad Pro")
        feed(&bridge, #"{"event":"vpn-connected","detail":"s"}"#, #"{"event":"pairing","state":"offered"}"#,
             #"{"event":"pairing","state":"settled"}"#)
        #expect(bridge.entry.step == "checking")
        // And one it knew from the start changes nothing.
        bridge = report(.bridge, label: "iPad Pro")
        feed(&bridge, #"{"event":"vpn-connected","detail":"s"}"#, #"{"event":"ready"}"#, #"{"event":"pairing","state":"settled"}"#)
        #expect(bridge.entry.state == "ready")
    }

    @Test("A service that stops by itself is started again sooner at first, and never less often than once a minute")
    func restartDelays() {
        #expect((1...8).map(RemoteServices.restartDelay(afterFailures:)) == [2, 4, 8, 16, 32, 60, 60, 60])
        #expect(RemoteServices.restartDelay(afterFailures: 0) == 2)
        #expect(RemoteServices.restartDelay(afterFailures: 10_000) == 60)
    }

    @Test("A host that fails as it starts was never up, so it is not started again; one that ran and then failed was")
    func neverUpIsNotRestarted() {
        #expect(!RemoteServices.isUp("starting"))
        // A bridge whose device is no longer paired says "failed" as its first word.
        var bridge = report(.bridge, label: "iPad Pro")
        feed(&bridge, #"{"event":"vpn-revoked"}"#)
        #expect(bridge.entry.state == "failed")
        #expect(!RemoteServices.isUp(bridge.entry.state))
        for state in ["running", "waiting", "connected", "ready", "offline"] { #expect(RemoteServices.isUp(state)) }
    }

    @Test("A code nobody used is not left in the text when the Mac is listed afresh")
    func staleCodeTextGoes() {
        var bridge = report(.bridge, label: "iPad Pro")
        feed(&bridge, #"{"event":"vpn-connected","detail":"s"}"#, #"{"event":"pairing","state":"offered"}"#,
             #"{"event":"pairing","state":"code","code":"123456"}"#)
        #expect(bridge.entry.detail?.contains("123 456") == true)
        // The helper that made the code went without a word, and another took its place.
        feed(&bridge, #"{"event":"pairing","state":"offered"}"#)
        #expect(bridge.entry.xcodePairing == nil)
        #expect(bridge.entry.step == "pairXcode")
        #expect(bridge.entry.detail?.contains("123") == false)
        #expect(bridge.entry.detail?.hasPrefix("Xcode on this Mac does not know iPad Pro yet.") == true)
    }

    @Test("Nothing but the listed fields reaches the status: no ports, sockets, identifiers or unknown events")
    func nothingElseIsKept() throws {
        var bridge = report(.bridge, label: "iPhone Duo")
        feed(&bridge, #"{"event":"vpn-mac","detail":"SECRET-ID"}"#, #"{"event":"vpn-connected","detail":"/private/tmp/SECRET-SOCKET"}"#,
             #"{"event":"endpoint","port":51234}"#, #"{"event":"something-new","token":"SECRET-TOKEN"}"#, "not json at all",
             #"{"event":"ready","port":51234,"received":1}"#)
        let text = String(decoding: try RemoteServices.encoder.encode(bridge.entry), as: UTF8.self)
        for secret in ["SECRET", "51234", "/private"] { #expect(!text.contains(secret)) }
    }

    @Test("The status keeps the shape the AXe app reads")
    func statusShape() throws {
        var server = RemoteServices.Entry("connected", pid: 7)
        server.devices = [.init(id: "aa11", name: "iPhone Duo", simulator: "iPhone 17 Pro", path: "relay")]
        server.activity = [.init(at: start, text: "iPhone Duo connected")]
        server.busy = true
        let status = RemoteServices.Status(axe: "2.4.0", server: server, bridge: RemoteServices.Entry("stopped"))
        let text = String(decoding: try RemoteServices.encoder.encode(status), as: UTF8.self)
        #expect(text == #"{"axe":"2.4.0","bridge":{"state":"stopped"},"schema":1,"server":{"activity":[{"at":"2027-01-15T08:00:00Z","text":"iPhone Duo connected"}],"busy":true,"devices":[{"id":"aa11","name":"iPhone Duo","path":"relay","simulator":"iPhone 17 Pro"}],"pid":7,"state":"connected"}}"#)
    }
}

@Suite("Remote bridge setup")
struct RemoteBridgeSetupTests {
    private let duo = RemoteBridge.Phone(id: "aa11", name: "iPhone Duo", bridgeID: "bb22")
    private let ipad = RemoteBridge.Phone(id: "cc33", name: "iPad Pro", bridgeID: nil)
    private let xcodeDuo = RemoteBridge.XcodeDevice(name: "iPhone Duo", udid: "00008160-001844641E280036")
    private let xcodeIPad = RemoteBridge.XcodeDevice(name: "iPad Pro M1", udid: "00008103-000000000000001E")

    private func resolve(_ choice: RemoteBridge.Choice = .init(), paired: [RemoteBridge.Phone], xcode: [RemoteBridge.XcodeDevice],
                         available: Bool = true, interface: String? = "en0", canPair: Bool = false, selected: String? = nil,
                         seen: Bool = true) -> RemoteBridge.Setup {
        RemoteBridge.resolve(choice: choice, paired: paired, xcodeDevices: xcode, available: available, interface: interface,
                             canPair: canPair, xcode: selected) { _ in seen }
    }

    /// As AXe Mirror 1.3 says of itself: it sends its own record over the VPN.
    private var newDuo: RemoteBridge.Phone {
        RemoteBridge.Phone(id: "aa11", name: "iPhone Duo", bridgeID: "bb22",
                           hello: MirrorHello(product: .mirror, version: "1.3", features: [.developerVPN, .pairingRelay, .deviceDiscovery], device: "iPhone19,4"))
    }

    @Test("A bridge whose device Xcode has forgotten is started again to find it over the VPN and pair it")
    func forgottenByXcode() {
        // Running for a device Xcode knew: the saved record, and Xcode's own name for it.
        let home = resolve(.init(udid: xcodeDuo.udid), paired: [newDuo], xcode: [xcodeDuo, xcodeIPad], canPair: true, seen: true)
        #expect(RemoteBridge.arguments(for: home, lan: nil, script: "server.py")
                == ["-B", "server.py", "bb22", "--viewer", "aa11", "--udid", xcodeDuo.udid])
        #expect(RemoteBridge.arguments(for: home, lan: "en7", script: "server.py")?.suffix(2) == ["--lan", "en7"])

        // Xcode forgets it: the bridge says so and stops, with a reason a person can read.
        var report = RemoteServiceReport(service: .bridge, pid: 7, label: "iPhone Duo", target: "aa11")
        report.consume(Data(#"{"event":"vpn-connected","detail":"10.78.69.2"}"#.utf8))
        report.consume(Data(#"{"event":"not-paired"}"#.utf8))
        #expect(report.entry.state == "failed")
        #expect(report.entry.xcodeState == "notPaired")
        #expect(report.exited(3) == RemoteServices.Entry("failed", "Xcode on this Mac no longer knows iPhone Duo, which has to be paired with it again."))

        // What was saved about it no longer leads to it, though Xcode still lists it as paired.
        var stale = RemoteServiceReport(service: .bridge, pid: 7, label: "iPhone Duo", target: "aa11")
        stale.consume(Data(#"{"event":"pairing","state":"settled"}"#.utf8))
        stale.consume(Data(#"{"event":"rediscovering"}"#.utf8))
        #expect(stale.entry.xcodeState == nil)
        #expect(stale.exited(4) == RemoteServices.Entry("failed", "iPhone Duo has changed since Xcode last connected to it. Looking for it again."))
        // Without that record the same choice finds it over its VPN, where it is paired if it has to be.
        let unsaved = resolve(.init(udid: xcodeDuo.udid), paired: [newDuo], xcode: [xcodeDuo], canPair: true, seen: false)
        #expect(RemoteBridge.arguments(for: unsaved, lan: nil, script: "server.py") == ["-B", "server.py", "bb22", "--viewer", "aa11"])

        // Worked out afresh, the same choice now finds the device over its VPN: no device is
        // named, and the bridge offers the pairing. Another device Xcode knows is not taken for it.
        let forgotten = resolve(.init(udid: xcodeDuo.udid), paired: [newDuo], xcode: [xcodeIPad], canPair: true, seen: true)
        #expect(forgotten.problem == nil)
        #expect(forgotten.overVPN == true)
        #expect(RemoteBridge.arguments(for: forgotten, lan: "en7", script: "server.py") == ["-B", "server.py", "bb22", "--viewer", "aa11"])

        // Paired again, the next start is for the device Xcode knows, as before.
        let again = resolve(.init(udid: xcodeDuo.udid), paired: [newDuo], xcode: [xcodeDuo, xcodeIPad], canPair: true, seen: true)
        #expect(RemoteBridge.arguments(for: again, lan: nil, script: "server.py")?.contains("--udid") == true)

        // A setup with something in the way is not run.
        #expect(RemoteBridge.arguments(for: resolve(paired: [], xcode: []), lan: nil, script: "server.py") == nil)
        #expect(RemoteBridge.arguments(for: resolve(paired: [duo], xcode: [xcodeDuo], seen: false), lan: nil, script: "server.py") == nil)
    }

    @Test("A Mac that has never met the device needs nothing but the pairing from AXe Mirror: the rest happens over the VPN")
    func neverMet() {
        // A cloud Mac: Xcode knows no device, and the device was never on its network.
        let cloud = resolve(paired: [newDuo], xcode: [], interface: "en0", canPair: true, seen: false)
        #expect(cloud.problem == nil)
        #expect(cloud.overVPN == true)
        #expect(cloud.xcodeDevice == nil)
        #expect(cloud.canPair)
        // Trusted by Xcode over a cable, never seen on Wi-Fi: found over the VPN, with no step on this network.
        let cabled = resolve(paired: [newDuo], xcode: [xcodeDuo], canPair: true, seen: false)
        #expect(cabled.problem == nil)
        #expect(cabled.overVPN == true)
        #expect(cabled.xcodeDevice == xcodeDuo)
        // The same without the helper: Xcode knows it, so nothing has to be paired.
        #expect(resolve(paired: [newDuo], xcode: [xcodeDuo], canPair: false, seen: false).overVPN == true)
        // A Mac off every network still starts: the bridge waits for one.
        #expect(resolve(paired: [newDuo], xcode: [], interface: nil, canPair: true, seen: false).problem == nil)
        // A device chosen before and since forgotten by Xcode is paired again, not refused.
        #expect(resolve(.init(udid: xcodeDuo.udid), paired: [newDuo], xcode: [], canPair: true, seen: false).overVPN == true)
    }

    @Test("What worked before is left as it was, and what cannot work says why")
    func neverMetLimits() {
        // Known to Xcode and seen on this network: served from what was saved, as in AXe 2.3.
        let home = resolve(paired: [newDuo], xcode: [xcodeDuo], canPair: true, seen: true)
        #expect(home.problem == nil)
        #expect(home.overVPN == nil)
        #expect(home.xcodeDevice == xcodeDuo)
        // An app from before 1.3 sends no record: the steps on this network are still asked for.
        #expect(resolve(paired: [duo], xcode: [xcodeDuo], canPair: true, seen: false).problem?.code == "notSeen")
        #expect(resolve(paired: [duo], xcode: [], canPair: true, seen: false).problem?.code == "notInXcode")
        // Without the helper a device Xcode does not know cannot be paired from here.
        let helpless = resolve(paired: [newDuo], xcode: [], canPair: false, seen: false)
        #expect(helpless.problem?.code == "notInXcode")
        #expect(helpless.overVPN == nil)
        // The only device Xcode knows is plainly another model: this one is new, and is paired
        // rather than taken for it.
        let ipad = RemoteBridge.XcodeDevice(name: "iPad Pro", udid: "00008103-00AA", model: "iPad13,8")
        let second = resolve(paired: [newDuo], xcode: [ipad], canPair: true, seen: true)
        #expect(second.xcodeDevice == nil)
        #expect(second.overVPN == true)
        // With no model to tell them apart the only one is still taken, as before.
        #expect(resolve(paired: [newDuo], xcode: [RemoteBridge.XcodeDevice(name: "Phone", udid: "00008103-00AA")], canPair: true, seen: true).overVPN == nil)
        // The set-up says which, in the shape the AXe app reads.
        let text = String(decoding: try! RemoteServices.encoder.encode(resolve(paired: [newDuo], xcode: [], canPair: true, seen: false)), as: UTF8.self)
        #expect(text.contains(#""overVPN":true"#))
        #expect(text.contains(#""canPair":true"#))
        #expect(!String(decoding: try! RemoteServices.encoder.encode(home), as: UTF8.self).contains("overVPN"))
    }

    @Test("Choosing another device does not keep the device before it as the one in Xcode")
    func anotherDevice() {
        let saved = RemoteBridge.Choice(viewer: "aa11", udid: xcodeDuo.udid, lan: "en0")
        #expect(saved.taking(.init(viewer: "cc33")) == .init(viewer: "cc33", udid: nil, lan: "en0"))
        #expect(saved.taking(.init(viewer: "cc33", udid: xcodeIPad.udid)).udid == xcodeIPad.udid)
        // The same device, or only which one it is in Xcode: the rest stays.
        #expect(saved.taking(.init(viewer: "aa11")) == saved)
        #expect(saved.taking(.init(udid: xcodeIPad.udid)) == .init(viewer: "aa11", udid: xcodeIPad.udid, lan: "en0"))
    }

    @Test("With one iPhone that has Developer VPN and the same name in Xcode, nothing has to be chosen")
    func settlesItself() {
        let setup = resolve(paired: [ipad, duo], xcode: [xcodeIPad, xcodeDuo])
        #expect(setup.problem == nil)
        #expect(setup.phone == duo)
        #expect(setup.xcodeDevice == xcodeDuo)
        #expect(setup.interface == "en0")
    }

    @Test("A Mac whose selected Xcode is older than 27 is told so before anything else, and a newer or unread one is not")
    func oldXcode() {
        let old = resolve(paired: [], xcode: [], selected: "26.5")
        #expect(old.problem == .init(code: "oldXcode", message: "The Wireless Bridge needs Xcode 27 or later, and Xcode 26.5 is selected on this Mac. "
                                     + "Select a newer Xcode with xcode-select in Terminal.", setUp: false))
        #expect(resolve(paired: [duo], xcode: [xcodeDuo], selected: "16.4").problem?.code == "oldXcode")
        // A copy without the bridge says that first: a newer Xcode would not give it one.
        #expect(resolve(paired: [duo], xcode: [xcodeDuo], available: false, selected: "26.5").problem?.code == "noBridge")
        for fine in ["27", "27.0", "27.3", "28.1.2", nil, "", "beta"] as [String?] {
            #expect(resolve(paired: [duo], xcode: [xcodeDuo], selected: fine).problem == nil, "\(fine ?? "nil")")
            #expect(!XcodeSelection.isTooOldForBridge(fine))
        }
        #expect(XcodeSelection.isTooOldForBridge("26.5.1"))
    }

    @Test("The check-list a person is shown is made with the setup, the same for the terminal and AXe for Mac")
    func checklist() {
        func lines(_ setup: RemoteBridge.Setup) -> [String] { setup.steps.map { ($0.done ? "ok " : "-- ") + $0.text } }
        // Known to Xcode and seen on this Wi-Fi.
        let settled = resolve(paired: [duo], xcode: [xcodeDuo])
        #expect(lines(settled) == ["ok Paired with AXe Mirror", "ok Developer VPN is set up in AXe Mirror",
                                   "ok Trusted by Xcode on this Mac", "ok Seen on this Wi-Fi"])
        #expect(settled.steps.map(\.detail) == ["iPhone Duo", nil, "iPhone Duo (00008160-001844641E280036)", nil])
        #expect(settled.summary == "Found in Xcode's devices")
        // A cloud Mac: nothing more is needed here, and the rest happens when the VPN connects.
        let cloud = resolve(paired: [newDuo], xcode: [], canPair: true, seen: false)
        #expect(lines(cloud) == ["ok Paired with AXe Mirror", "ok Developer VPN is set up in AXe Mirror",
                                 "ok Pairs with Xcode from its own Settings when the VPN connects",
                                 "ok Found through its Developer VPN, on any network"])
        #expect(cloud.summary == "New to Xcode on this Mac")
        let cabled = resolve(paired: [newDuo], xcode: [xcodeDuo], canPair: true, seen: false)
        #expect(lines(cabled)[2...] == ["ok Trusted by Xcode on this Mac", "ok Found through its Developer VPN, on any network"])
        // What is missing is not ticked.
        let unseen = resolve(paired: [duo], xcode: [xcodeDuo], seen: false)
        #expect(lines(unseen).last == "-- Seen on this Wi-Fi")
        let nobody = resolve(paired: [], xcode: [])
        #expect(lines(nobody) == ["-- Paired with AXe Mirror", "-- Developer VPN is set up in AXe Mirror",
                                  "-- Trusted by Xcode on this Mac", "-- Seen on this Wi-Fi"])
        #expect(nobody.summary == "Pair an iPhone with AXe Mirror first")
        #expect(resolve(paired: [ipad], xcode: []).summary == "Not found in Xcode's devices")
        #expect(resolve(paired: [duo], xcode: [xcodeDuo], available: false).summary == "This copy of axe does not include the bridge")
    }

    @Test("A problem says whether set-up can clear it, and whether looking for the device does")
    func whatAProblemAllows() {
        func problem(_ setup: RemoteBridge.Setup) -> [Bool]? { setup.problem.map { [$0.setUp, $0.clearedByLooking] } }
        #expect(problem(resolve(paired: [duo], xcode: [xcodeDuo], available: false)) == [false, false])
        #expect(problem(resolve(paired: [duo], xcode: [xcodeDuo], selected: "26.5")) == [false, false])
        #expect(problem(resolve(paired: [], xcode: [])) == [true, false])
        #expect(resolve(paired: [], xcode: []).problem?.message == "Pair an iPhone with AXe Mirror to use the bridge.")
        #expect(problem(resolve(paired: [duo], xcode: []))  == [true, false])
        // Turning the bridge on looks for the device, so this is nothing to warn of beforehand.
        #expect(problem(resolve(paired: [duo], xcode: [xcodeDuo], seen: false)) == [true, true])
    }

    @Test("Each thing in the way is named, most basic first")
    func problems() {
        #expect(resolve(paired: [duo], xcode: [xcodeDuo], available: false).problem?.code == "noBridge")
        #expect(resolve(paired: [], xcode: [xcodeDuo]).problem?.code == "notPaired")
        #expect(resolve(paired: [ipad], xcode: [xcodeDuo]).problem?.code == "noDeveloperVPN")
        // Two that cannot do it: there is nothing to choose between.
        let other = RemoteBridge.Phone(id: "ff66", name: "iPhone", bridgeID: nil)
        #expect(resolve(paired: [ipad, other], xcode: [xcodeDuo]).problem?.code == "noDeveloperVPN")
        #expect(resolve(.init(viewer: "iphone"), paired: [ipad, other], xcode: [xcodeDuo]).problem?.message.hasPrefix("iPhone has not connected to this Mac from an AXe Mirror that has the Developer VPN.") == true)
        #expect(resolve(paired: [duo], xcode: []).problem?.code == "notInXcode")
        #expect(resolve(paired: [duo], xcode: [xcodeDuo], interface: nil).problem?.code == "noNetwork")
        #expect(resolve(paired: [duo], xcode: [xcodeDuo], seen: false).problem?.code == "notSeen")
    }

    @Test("A person is asked only when the names do not settle it, and what they chose is used")
    func choices() {
        let second = RemoteBridge.Phone(id: "dd44", name: "Work iPhone", bridgeID: "ee55")
        #expect(resolve(paired: [duo, second], xcode: [xcodeDuo]).problem?.code == "choosePhone")
        #expect(resolve(.init(viewer: "work iphone"), paired: [duo, second], xcode: [xcodeDuo]).phone == second)
        #expect(resolve(.init(viewer: "dd44"), paired: [duo, second], xcode: [xcodeDuo]).phone == second)

        // iOS reports a generic name to an app, so the paired name often differs from Xcode's.
        let generic = RemoteBridge.Phone(id: "aa11", name: "iPhone", bridgeID: "bb22")
        #expect(resolve(paired: [generic], xcode: [xcodeDuo]).xcodeDevice == xcodeDuo)
        #expect(resolve(paired: [generic], xcode: [xcodeDuo, xcodeIPad]).problem?.code == "chooseXcodeDevice")
        // The app says which model it runs on, and so does Xcode: one of that model is the one.
        var modelled = generic
        modelled.hello = MirrorHello(product: .mirror, version: "1.3", features: [.developerVPN], device: "iPhone19,4")
        var duoByModel = xcodeDuo, iPadByModel = xcodeIPad
        duoByModel.name = "Sam’s iPhone Duo"
        duoByModel.model = "iPhone19,4"
        iPadByModel.model = "iPad13,4"
        let matched = resolve(paired: [modelled], xcode: [iPadByModel, duoByModel])
        #expect(matched.xcodeDevice == duoByModel)
        #expect(matched.problem == nil)
        // Two of the same model are still a choice.
        var twin = duoByModel
        twin.udid = "00008160-000000000000002E"
        #expect(resolve(paired: [modelled], xcode: [duoByModel, twin]).problem?.code == "chooseXcodeDevice")
        let chosen = resolve(.init(udid: xcodeDuo.udid.lowercased()), paired: [generic], xcode: [xcodeDuo, xcodeIPad])
        #expect(chosen.xcodeDevice == xcodeDuo)
        #expect(chosen.problem == nil)
        #expect(resolve(.init(lan: "en7"), paired: [duo], xcode: [xcodeDuo], interface: "en0").interface == "en7")
    }
}
