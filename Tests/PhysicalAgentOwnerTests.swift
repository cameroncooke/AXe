import FBSimulatorControl
import Foundation
import Testing
@testable import AXe

/// Agent mode's device executor driven through the agent controller, against a device that is a tree
/// in memory. What the device answers is modelled on the AXe Playground's controls page as an iPhone
/// Duo (iOS 27.3) reported it on 2 December 2026: a flat list of elements under the application.
@Suite("Physical agent executor")
@MainActor
struct PhysicalAgentOwnerTests {
    /// A device with one app on screen: a button, a switch, a text field and a slider.
    final class FakeDevice: PhysicalAgentDevice, @unchecked Sendable {
        let display: PhysicalDeviceDisplay
        private let lock = NSLock()
        private var taps = 0
        private var switchOn = false
        private var text = ""
        private var focused = false
        private var slider = 0.5
        private var finger: CGPoint?
        private var covered = false
        /// The tap button's label; `relabel` changes it with no push, as an app can.
        private var buttonLabel = "Tap counter"
        /// The text in the button's row; `retitle` changes it with no push, as a list's row can.
        private var rowTitle = "Row A"
        /// Whether an input's check is offered the last read, as the broker offers it while the device
        /// has pushed nothing since.
        private var keepReads = false
        private var lastTree: Data?
        private(set) var touches: [[PhysicalTouchStep]] = []
        private(set) var keys: [[PhysicalKeyStep]] = []
        private(set) var reads = 0

        static let button = CGRect(x: 24, y: 100, width: 300, height: 40)
        static let rowText = CGRect(x: 330, y: 110, width: 60, height: 20)
        static let toggle = CGRect(x: 24, y: 160, width: 63, height: 28)
        static let field = CGRect(x: 24, y: 220, width: 300, height: 38)
        static let sliderFrame = CGRect(x: 24, y: 300, width: 300, height: 34)
        /// A UISlider's thumb stops half its thickness from each end.
        static let track = (start: 24.0 + 17, length: 300.0 - 34)

        init() throws {
            display = try PhysicalAgentTreeTests.display(current: "rot0", id: 1, secondary: false)
        }

        func cover(_ value: Bool) { lock.withLock { covered = value } }
        func keep(_ value: Bool) { lock.withLock { keepReads = value } }
        func relabel(_ label: String) { lock.withLock { buttonLabel = label } }
        func retitle(_ title: String) { lock.withLock { rowTitle = title } }
        var state: (taps: Int, switchOn: Bool, text: String, slider: Double, fingerDown: Bool) {
            lock.withLock { (taps, switchOn, text, slider, finger != nil) }
        }

        func agentDisplay() async throws -> PhysicalDeviceDisplay { display }

        func agentCheckTree(pid: Int32?, maxAge: Duration) async throws -> (json: Data, display: PhysicalDeviceDisplay, reused: Bool) {
            if let kept = lock.withLock({ keepReads ? lastTree : nil }) { return (kept, display, true) }
            let tree = try await agentTree(pid: pid, everyApplication: false)
            return (tree.json, tree.display, false)
        }

        func agentTree(pid: Int32?, everyApplication: Bool) async throws -> (json: Data, display: PhysicalDeviceDisplay) {
            let json: String = lock.withLock {
                reads += 1
                func frame(_ rect: CGRect) -> String {
                    #"{"x":\#(rect.minX),"y":\#(rect.minY),"width":\#(rect.width),"height":\#(rect.height)}"#
                }
                return #"""
                [{"type":"Application","AXLabel":"Playground","pid":101,"enabled":true,"frame":{"x":0,"y":0,"width":402,"height":874},"children":[
                  {"type":"StaticText","AXLabel":"\#(rowTitle)","pid":101,"enabled":true,"frame":\#(frame(Self.rowText)),"children":[]},
                  {"type":"Button","role":"AXButton","AXUniqueId":"feature.tap","AXLabel":"\#(buttonLabel)","AXValue":"\#(taps)","pid":101,"enabled":true,"hidden":false,"focused":false,"frame":\#(frame(Self.button)),"children":[]},
                  {"type":"CheckBox","role":"AXCheckBox","AXUniqueId":"feature.switch","AXLabel":"Switch control","AXValue":"\#(switchOn ? 1 : 0)","pid":101,"enabled":true,"hidden":false,"focused":false,"frame":\#(frame(Self.toggle)),"children":[]},
                  {"type":"TextField","role":"AXTextField","AXUniqueId":"feature.text","AXLabel":"Text entry","AXValue":"\#(text)","pid":101,"enabled":true,"hidden":false,"focused":\#(focused),"frame":\#(frame(Self.field)),"children":[]},
                  {"type":"Slider","role":"AXSlider","AXUniqueId":"feature.slider","AXLabel":"Horizontal value","AXValue":"\#(Int((slider * 100).rounded()))%","pid":101,"enabled":true,"hidden":false,"focused":false,"frame":\#(frame(Self.sliderFrame)),"children":[]}]}]
                """#
            }
            lock.withLock { lastTree = Data(json.utf8) }
            return (Data(json.utf8), display)
        }

        func agentHit(at point: CGPoint, on display: PhysicalDeviceDisplay, detail: PhysicalAgentHit.Detail) async throws -> PhysicalAgentHit? {
            lock.withLock {
                if covered { return PhysicalAgentHit(pid: 55, identifier: nil, frame: CGRect(x: 0, y: 0, width: 270, height: 140)) }
                if Self.rowText.contains(point) {
                    var text = PhysicalAgentHit(pid: 101, identifier: nil, frame: Self.rowText)
                    if detail == .label || detail == .focus { text.label = rowTitle }
                    return text
                }
                let elements: [(CGRect, String)] = [(Self.button, "feature.tap"), (Self.toggle, "feature.switch"),
                                                    (Self.field, "feature.text"), (Self.sliderFrame, "feature.slider")]
                guard let (frame, identifier) = elements.first(where: { $0.0.contains(point) }) else { return nil }
                var hit = PhysicalAgentHit(pid: 101, identifier: identifier, frame: frame)
                if detail == .focus || detail == .label {
                    hit.label = ["feature.tap": buttonLabel, "feature.switch": "Switch control", "feature.text": "Text entry",
                                 "feature.slider": "Horizontal value"][identifier]
                }
                if detail == .focus { hit.focused = identifier == "feature.text" && focused }
                if detail == .value, identifier == "feature.slider" {
                    hit.value = String(slider * 100)
                    hit.minimum = 0
                    hit.maximum = 100
                }
                return hit
            }
        }

        func agentPress(at point: CGPoint, on display: PhysicalDeviceDisplay, identifier: String) async throws -> PhysicalSemanticPressReceipt {
            lock.withLock {
                let before = switchOn
                switchOn.toggle()
                return PhysicalSemanticPressReceipt(identifier: identifier, stateBefore: before, stateAfter: switchOn,
                    readbackCount: 1, outcome: "switchValueChangedObserved", delivery: "nativeReplyAccepted")
            }
        }

        func agentTouch(_ steps: [PhysicalTouchStep], on display: PhysicalDeviceDisplay, partial: Bool) async throws {
            lock.withLock {
                lastTree = nil
                touches.append(steps)
                for step in steps {
                    guard let point = step.points.first else { continue }
                    switch step.phase {
                    case .down:
                        finger = point
                    case .move:
                        // The knob follows a finger that went down on the slider.
                        if let held = finger, Self.sliderFrame.insetBy(dx: -40, dy: -20).contains(held) {
                            slider = min(max(slider + (point.x - held.x) / Self.track.length, 0), 1)
                        }
                        finger = point
                    case .up:
                        if let held = finger, hypot(held.x - point.x, held.y - point.y) < 4 {
                            if Self.button.contains(point) { taps += 1 }
                            if Self.toggle.contains(point) { switchOn.toggle() }
                            if Self.field.contains(point) { focused = true }
                        }
                        finger = nil
                    }
                }
            }
        }

        func agentKeys(_ steps: [PhysicalKeyStep]) async throws {
            lock.withLock {
                lastTree = nil
                keys.append(steps)
                guard focused else { return }
                for step in steps where step.pressed {
                    switch step.code {
                    case 4...29: text.append(Character(UnicodeScalar(UInt8(step.code) - 4 + 97)))
                    case 40: focused = false
                    case 42: if !text.isEmpty { text.removeLast() }
                    default: break
                    }
                }
            }
        }
    }

    struct Harness {
        let device: FakeDevice
        let controller: AgentModeController

        @MainActor init() throws {
            let device = try FakeDevice()
            let owner = PhysicalAgentOwner(udid: "00000001-0000000000000001", device: device)
            self.device = device
            controller = AgentModeController(simulatorUDID: "00000001-0000000000000001", logger: AxeLogger(), owner: owner,
                discoverDisplay: { _ in try await owner.discoverDisplay() })
        }

        func send(_ agent: AgentModeRequest) async -> SelectedHIDResponse {
            var request = SelectedHIDRequest(version: SelectedHIDRequest.version, requestID: UUID(),
                screenID: nil, screenUUID: nil, operation: .complete, token: nil, payload: .contact([]))
            request.payload = .agent(agent)
            return await controller.perform(request)
        }

        func capture() async throws -> AgentModeCapture {
            try #require(await send(AgentModeRequest(kind: .describe)).agent?.data.capture)
        }

        static func ref(_ capture: AgentModeCapture, _ label: String) throws -> String {
            let rows = capture.targets + capture.scroll + capture.text
            let row = try #require(rows.first { $0.split(separator: "|", omittingEmptySubsequences: false).dropFirst(3).first == Substring(label) })
            return String(row.prefix { $0 != "|" })
        }
    }

    @Test("A capture of a flat device tree has its controls and one scroll area, and names the display")
    func capture() async throws {
        let harness = try Harness()
        let capture = try await harness.capture()
        #expect(capture.applicationPID == 101)
        #expect(capture.context.bootIdentity == "device:00000001-0000000000000001")
        #expect(capture.targets.contains { $0.contains("|button|Tap counter|") })
        #expect(capture.targets.contains { $0.contains("|slider|Horizontal value|") })
        #expect((capture.targets + capture.scroll).contains { $0.contains("swipe") })
    }

    @Test("A ref tap reads again, asks the device what is at the point, and taps the control's middle")
    func tap() async throws {
        let harness = try Harness()
        let capture = try await harness.capture()
        let reads = harness.device.reads
        let response = await harness.send(AgentModeRequest(kind: .tap, snapshotID: capture.snapshotID,
                                                           ref: try Harness.ref(capture, "Tap counter")))
        #expect(response.agent?.didError == false)
        #expect(harness.device.state.taps == 1)
        #expect(harness.device.touches.count == 1)
        #expect(harness.device.touches[0].first?.points.first == CGPoint(x: FakeDevice.button.midX, y: FakeDevice.button.midY))
        // Its own read before the tap and the replacement capture after it.
        #expect(harness.device.reads == reads + 2)
        #expect(response.agent?.data.action?.outcome == "enqueuedAndDrained")
        #expect(response.agent?.data.capture?.snapshotID != capture.snapshotID)
    }

    @Test("A ref tap's check uses the read kept since the capture when the device confirms the control at its place")
    func keptRead() async throws {
        let harness = try Harness()
        harness.device.keep(true)
        let capture = try await harness.capture()
        let reads = harness.device.reads
        let response = await harness.send(AgentModeRequest(kind: .tap, snapshotID: capture.snapshotID,
                                                           ref: try Harness.ref(capture, "Tap counter")))
        #expect(response.agent?.didError == false)
        #expect(harness.device.state.taps == 1)
        // Only the replacement capture is read: the check used the capture's read.
        #expect(harness.device.reads == reads + 1)
    }

    @Test("A kept read the device does not confirm is read again, and a control that changed is not tapped")
    func keptReadOutOfDate() async throws {
        let harness = try Harness()
        harness.device.keep(true)
        let capture = try await harness.capture()
        // The app changes the button with no push: the kept read still says "Tap counter".
        harness.device.relabel("Delete everything")
        let reads = harness.device.reads
        let response = await harness.send(AgentModeRequest(kind: .tap, snapshotID: capture.snapshotID,
                                                           ref: try Harness.ref(capture, "Tap counter")))
        #expect(response.agent?.didError == true)
        #expect(harness.device.touches.isEmpty && harness.device.state.taps == 0)
        // The device's answer sent the check to a fresh read, which no longer holds the control.
        #expect(harness.device.reads > reads)
    }

    @Test("A kept read is not confirmed by a control whose label is only part of the one captured")
    func keptReadShorterLabel() async throws {
        let harness = try Harness()
        harness.device.keep(true)
        let capture = try await harness.capture()
        // "Tap counter" becomes "Tap": same size, same identifier, a label the old one contains.
        harness.device.relabel("Tap")
        let response = await harness.send(AgentModeRequest(kind: .tap, snapshotID: capture.snapshotID,
                                                           ref: try Harness.ref(capture, "Tap counter")))
        #expect(response.agent?.didError == true)
        #expect(harness.device.touches.isEmpty && harness.device.state.taps == 0)
    }

    @Test("A kept read is not confirmed when the text in the control's row changed with no push")
    func keptReadRowChanged() async throws {
        let harness = try Harness()
        harness.device.keep(true)
        let capture = try await harness.capture()
        // A list scrolled by one row: the same button at the same place, another row's title beside it.
        harness.device.retitle("Row B")
        let reads = harness.device.reads
        let response = await harness.send(AgentModeRequest(kind: .tap, snapshotID: capture.snapshotID,
                                                           ref: try Harness.ref(capture, "Tap counter")))
        #expect(response.agent?.didError == true)
        #expect(harness.device.touches.isEmpty && harness.device.state.taps == 0)
        #expect(harness.device.reads > reads)
    }

    @Test("A control another process covers is refused with nothing sent")
    func covered() async throws {
        let harness = try Harness()
        let capture = try await harness.capture()
        harness.device.cover(true)
        let response = await harness.send(AgentModeRequest(kind: .tap, snapshotID: capture.snapshotID,
                                                           ref: try Harness.ref(capture, "Tap counter")))
        #expect(response.agent?.error?.code == "targetCovered")
        #expect(harness.device.touches.isEmpty && harness.device.state.taps == 0)
        // The refusal carries the current screen, as on a simulator.
        #expect(response.agent?.data.capture != nil)
    }

    @Test("A ref from before the screen changed is refused, then taken up on the new screen when the control is the same")
    func changedScreen() async throws {
        let harness = try Harness()
        let capture = try await harness.capture()
        // Another control's value changes: the fingerprint differs, the tapped control does not.
        _ = try await harness.device.agentPress(at: .zero, on: harness.device.display, identifier: "feature.switch")
        let response = await harness.send(AgentModeRequest(kind: .tap, snapshotID: capture.snapshotID,
                                                           ref: try Harness.ref(capture, "Tap counter")))
        #expect(response.agent?.didError == false)
        #expect(response.agent?.data.action?.retried == true)
        #expect(harness.device.state.taps == 1)
    }

    @Test("Typing needs the field's focus, and stops when a key takes it away")
    func typing() async throws {
        let harness = try Harness()
        var capture = try await harness.capture()
        let unfocused = await harness.send(AgentModeRequest(kind: .typeText, snapshotID: capture.snapshotID,
            ref: try Harness.ref(capture, "Text entry"), text: "ab"))
        #expect(unfocused.agent?.didError == true)
        #expect(harness.device.keys.isEmpty)

        capture = try await harness.capture()
        capture = try #require(await harness.send(AgentModeRequest(kind: .tap, snapshotID: capture.snapshotID,
            ref: try Harness.ref(capture, "Text entry"))).agent?.data.capture)
        let typed = await harness.send(AgentModeRequest(kind: .typeText, snapshotID: capture.snapshotID,
            ref: try Harness.ref(capture, "Text entry"), text: "ab"))
        #expect(typed.agent?.didError == false)
        #expect(harness.device.state.text == "ab")

        // Return takes the focus; the key after it is not sent.
        capture = try #require(typed.agent?.data.capture)
        let lost = await harness.send(AgentModeRequest(kind: .keySequence, snapshotID: capture.snapshotID,
            ref: try Harness.ref(capture, "Text entry"), keyEvents: [.down(40), .up(40), .down(4), .up(4)]))
        #expect(lost.agent?.error?.code == "fieldNotFocused")
        #expect(harness.device.state.text == "ab")
    }

    @Test("A slider is dragged to a percentage and to an end, and the finger always comes up")
    func slider() async throws {
        let harness = try Harness()
        var capture = try await harness.capture()
        let quarter = await harness.send(AgentModeRequest(kind: .sliderPercentage, snapshotID: capture.snapshotID,
            ref: try Harness.ref(capture, "Horizontal value"), sliderPercentage: 25))
        #expect(quarter.agent?.didError == false)
        #expect(abs(harness.device.state.slider - 0.25) <= 0.015)
        #expect(!harness.device.state.fingerDown)
        #expect(quarter.agent?.data.action?.sliderValue?.finalValue.map { abs($0 - 25) <= 1.5 } == true)

        capture = try #require(quarter.agent?.data.capture)
        let maximum = await harness.send(AgentModeRequest(kind: .sliderEndpoint, snapshotID: capture.snapshotID,
            ref: try Harness.ref(capture, "Horizontal value"), sliderEndpoint: .maximum))
        #expect(maximum.agent?.didError == false)
        #expect(harness.device.state.slider >= 0.99)
        #expect(!harness.device.state.fingerDown)
    }

    @Test("An accessibility press goes to the switch with no touch")
    func press() async throws {
        let harness = try Harness()
        let capture = try await harness.capture()
        let response = await harness.send(AgentModeRequest(kind: .press, snapshotID: capture.snapshotID,
            ref: try Harness.ref(capture, "Switch control")))
        #expect(response.agent?.didError == false)
        #expect(harness.device.state.switchOn)
        #expect(harness.device.touches.isEmpty)
    }

    @Test("Web content is refused on a device before anything is read")
    func web() async throws {
        let harness = try Harness()
        var describe = AgentModeRequest(kind: .describe)
        describe.includeWebContent = true
        let response = await harness.send(describe)
        #expect(response.agent?.error?.code == "unsupportedOnDevice")
    }
}
