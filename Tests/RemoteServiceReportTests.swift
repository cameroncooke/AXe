import Foundation
import Testing
@testable import AXe

/// `axe remote status` is what the AXe Remote app shows, so what a host's events turn into is the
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
             #"{"event":"installRequested","bundleID":"com.example.weather","name":"Weather","version":"1.4","build":"12",\#(duo)}"#, from: 20)
        #expect(server.entry.busy == true)
        #expect(server.entry.devices == [.init(id: "aa11", name: "iPhone Duo", simulator: "iPhone 17 Pro", path: "direct")])
        #expect(server.entry.activity?.map(\.text) == ["iPhone Duo connected", "iPhone Duo opened iPhone 17 Pro", "iPhone Duo is installing Weather 1.4 (12)"])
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
        entry = at(#"{"event":"advertising","interface":"en0","vpn":"agent","port":49151}"#, 5)
        #expect([entry.state, entry.step] == ["waiting", "xcode"], "waiting for Xcode must not hide what the person was asked to do")
        entry = at(#"{"event":"control-waiting","port":49151}"#, 6)
        #expect([entry.state, entry.step] == ["waiting", "joinWiFi"])
        entry = at(#"{"event":"handshake","version":26,"allowsTunnel":true}"#, 7)
        #expect([entry.state, entry.step] == ["connected", "xcode"])
        entry = at(#"{"event":"waiting"}"#, 8)
        #expect(entry.state == "connected")
        entry = at(#"{"event":"ready","port":49153,"received":4096,"passcodeRequired":true,"unlockedSinceBoot":true}"#, 9)
        #expect([entry.state, entry.step] == ["ready", nil])
        #expect(entry.busy == nil)
        #expect(at(#"{"event":"traffic","busy":true}"#, 10).busy == true)
        #expect(at(#"{"event":"traffic","busy":false}"#, 20).busy == nil)
        #expect(at(#"{"event":"ready","port":49153,"received":9000}"#, 30).activity?.map(\.text)
                == ["iPhone Duo turned on Developer VPN", "Xcode connected to iPhone Duo", "Xcode is using iPhone Duo"])
        entry = at(#"{"event":"vpn-disconnected","detail":""}"#, 40)
        #expect([entry.state, entry.step] == ["waiting", "developerVPN"])
        #expect(entry.devices == nil)
        #expect(entry.activity?.last?.text == "The link to iPhone Duo dropped")
    }

    @Test("A bridge that gives up keeps running and says how to try again; a revoked pairing fails")
    func bridgeFailures() {
        var bridge = report(.bridge, label: "iPhone Duo")
        feed(&bridge, #"{"event":"vpn-mac","detail":"ab12"}"#, #"{"event":"vpn-connected","detail":"/s"}"#,
             #"{"event":"error","reason":"RemotePairing did not answer within three minutes."}"#)
        #expect(bridge.entry.state == "failed")
        feed(&bridge, #"{"event":"bridge-stopped","code":1,"action":"Reconnect the VPN to retry."}"#, from: 5)
        #expect([bridge.entry.state, bridge.entry.step] == ["waiting", "reconnect"])
        #expect(bridge.entry.detail == "iPhone Duo did not answer Xcode in three minutes. Turn Developer VPN off and on again in AXe Mirror to retry.")
        feed(&bridge, #"{"event":"vpn-revoked"}"#, from: 9)
        #expect(bridge.exited(0) == RemoteServices.Entry("failed", "iPhone Duo is no longer paired."))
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

    @Test("The status keeps the shape the AXe Remote app reads")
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
                         available: Bool = true, interface: String? = "en0", seen: Bool = true) -> RemoteBridge.Setup {
        RemoteBridge.resolve(choice: choice, paired: paired, xcodeDevices: xcode, available: available, interface: interface) { _ in seen }
    }

    @Test("With one iPhone that has Developer VPN and the same name in Xcode, nothing has to be chosen")
    func settlesItself() {
        let setup = resolve(paired: [ipad, duo], xcode: [xcodeIPad, xcodeDuo])
        #expect(setup.problem == nil)
        #expect(setup.phone == duo)
        #expect(setup.xcodeDevice == xcodeDuo)
        #expect(setup.interface == "en0")
    }

    @Test("Each thing in the way is named, most basic first")
    func problems() {
        #expect(resolve(paired: [duo], xcode: [xcodeDuo], available: false).problem?.code == "noBridge")
        #expect(resolve(paired: [], xcode: [xcodeDuo]).problem?.code == "notPaired")
        #expect(resolve(paired: [ipad], xcode: [xcodeDuo]).problem?.code == "noDeveloperVPN")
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
        let chosen = resolve(.init(udid: xcodeDuo.udid.lowercased()), paired: [generic], xcode: [xcodeDuo, xcodeIPad])
        #expect(chosen.xcodeDevice == xcodeDuo)
        #expect(chosen.problem == nil)
        #expect(resolve(.init(lan: "en7"), paired: [duo], xcode: [xcodeDuo], interface: "en0").interface == "en7")
    }
}
