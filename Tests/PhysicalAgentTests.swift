import FBSimulatorControl
import Foundation
import Testing
@testable import AXe

/// Agent mode on a physical device: the pure parts. The tree shapes follow reads of the AXe Playground
/// on an iPhone Duo (iOS 27.3) on 2 December 2026; process numbers and names are invented.
@Suite("Physical agent tree")
struct PhysicalAgentTreeTests {
    static let tree = #"""
    [{"type":"Application","AXLabel":"Playground","pid":101,"frame":{"x":0,"y":0,"width":669,"height":951},"children":[
       {"type":"Button","AXUniqueId":"feature.tap","AXLabel":"Tap counter","pid":101,"enabled":true,"focused":false,
        "frame":{"x":108,"y":266,"width":337,"height":38},"children":[
          {"type":"StaticText","AXLabel":"Tap counter","pid":101,"frame":{"x":200,"y":276,"width":120,"height":18},"children":[]}]},
       {"type":"TextField","AXUniqueId":"feature.text","AXLabel":"Text entry","AXValue":"abc","pid":101,"enabled":true,"focused":true,
        "frame":{"x":108,"y":320,"width":337,"height":34},"children":[]},
       {"type":"Group","pid":101,"frame":{"x":0,"y":600,"width":669,"height":351},"children":[
          {"type":"Button","AXLabel":"q","pid":101,"frame":{"x":4,"y":610,"width":60,"height":42},"children":[]}]}]},
     {"type":"Application","AXLabel":"Settings","pid":202,"frame":{"x":0,"y":0,"width":669,"height":951},"children":[
       {"type":"Button","AXLabel":"Wi-Fi","pid":202,"frame":{"x":502,"y":414,"width":365,"height":52},"children":[]}]}]
    """#

    static func roots() throws -> [FBSimulatorAXNode] { try PhysicalAgentTree.roots(json: Data(tree.utf8)) }

    static func identity(_ type: String, _ identifier: String = "", _ label: String = "", _ occurrence: Int = 0) -> UInt64 {
        PhysicalAgentTree.identity(name: [type, identifier, label].joined(separator: "\u{1f}"), occurrence: occurrence)
    }

    @Test("An element's identity is what it is, the same on every read and wherever it sits in the tree")
    func identities() throws {
        let first = try Self.roots(), second = try Self.roots()
        let playground = first[0]
        #expect(playground.nativeIdentity == FBSimulatorAXNativeIdentity(pid: 101, objectID: Self.identity("Application", "", "Playground")))
        #expect(playground.children[0].nativeIdentity?.objectID == Self.identity("Button", "feature.tap", "Tap counter"))
        #expect(playground.children[0].nativeIdentity == second[0].children[0].nativeIdentity)
        // An application that reports containers of its own gets no scroll area added.
        #expect(playground.children.count == 3 && playground.children[0].type == "Button")
        // The same name in another application is another element.
        #expect(first[1].children[0].children[0].nativeIdentity?.pid == 202)
        #expect(playground.children[1].focused == true)
        // An element above it scrolling off the screen leaves an element's identity as it was.
        let scrolled = try PhysicalAgentTree.roots(json: Data(Self.tree.replacingOccurrences(
            of: #"{"type":"Button","AXUniqueId":"feature.tap","AXLabel":"Tap counter","pid":101,"enabled":true,"focused":false,"#,
            with: #"{"type":"Image","pid":101,"#).utf8))[0]
        #expect(scrolled.children[1].nativeIdentity == playground.children[1].nativeIdentity)
        // Elements with the same name are told apart by their order.
        let twins = try PhysicalAgentTree.roots(json: Data(#"""
        [{"type":"Application","AXLabel":"Twins","pid":7,"frame":{"x":0,"y":0,"width":100,"height":100},"children":[
          {"type":"Button","AXLabel":"Delete","pid":7,"frame":{"x":0,"y":0,"width":10,"height":10},"children":[
            {"type":"Button","AXLabel":"Delete","pid":7,"frame":{"x":0,"y":0,"width":5,"height":5},"children":[]}]},
          {"type":"Button","AXLabel":"Delete","pid":7,"frame":{"x":0,"y":20,"width":10,"height":10},"children":[]}]}]
        """#.utf8))[0]
        let ids = [twins.children[0], twins.children[0].children[0], twins.children[1]].compactMap { $0.nativeIdentity?.objectID }
        #expect(Set(ids).count == 3 && ids.allSatisfy { $0 > 0 })
        // One of them scrolling away must not hand its identity to the next: each is named with its place.
        let scrolledTwins = try PhysicalAgentTree.roots(json: Data(#"""
        [{"type":"Application","AXLabel":"Twins","pid":7,"frame":{"x":0,"y":0,"width":100,"height":100},"children":[
          {"type":"Group","pid":7,"frame":{"x":0,"y":0,"width":100,"height":100},"children":[
            {"type":"Button","AXLabel":"Delete","pid":7,"frame":{"x":0,"y":0,"width":10,"height":10},"children":[]},
            {"type":"Button","AXLabel":"Delete","pid":7,"frame":{"x":0,"y":20,"width":10,"height":10},"children":[]}]}]}]
        """#.utf8))[0].children[0]
        #expect(scrolledTwins.children[1].nativeIdentity == twins.children[1].nativeIdentity)
        #expect(scrolledTwins.children[0].nativeIdentity != twins.children[0].children[0].nativeIdentity)
    }

    @Test("A flat application, as a device reports one, gets one scroll area around its elements")
    func scrollArea() throws {
        // Settings above is flat: one button, straight under the application.
        let settings = try Self.roots()[1]
        #expect(settings.children.count == 1)
        let area = settings.children[0]
        #expect(area.type == "ScrollView" && area.pid == 202)
        #expect(area.frame == CGRect(x: 502, y: 414, width: 365, height: 52))
        #expect(area.children.count == 1 && area.children[0].label == "Wi-Fi")
        #expect(area.nativeIdentity?.objectID == Self.identity("ScrollView"))
        #expect(area.children[0].nativeIdentity?.objectID == Self.identity("Button", "", "Wi-Fi"))
    }

    @Test("A request keeps to the application it names, or the first on screen")
    func application() throws {
        let roots = try Self.roots()
        #expect(try PhysicalAgentTree.application(in: roots, pid: nil).pid == 101)
        #expect(try PhysicalAgentTree.application(in: roots, pid: 202).label == "Settings")
        #expect(throws: AgentModeFailure.self) { try PhysicalAgentTree.application(in: roots, pid: 303) }
        #expect(throws: AgentModeFailure.self) { try PhysicalAgentTree.application(in: [], pid: nil) }
    }

    @Test("A live lookup clears a target it finds, finds inside, or finds around; anything else covers it")
    func cover() throws {
        let playground = try Self.roots()[0]
        let button = playground.children[0]
        let point = CGPoint(x: 276.5, y: 285)
        func hit(_ pid: Int32, _ identifier: String?, _ size: CGSize) -> PhysicalAgentHit {
            // The device reports the frame from the app's own pane: only its size can be compared.
            PhysicalAgentHit(pid: pid, identifier: identifier, frame: CGRect(origin: CGPoint(x: 12, y: 12), size: size))
        }
        #expect(PhysicalAgentTree.cover(of: button, at: point, hit: nil, in: playground) == .clear)
        #expect(PhysicalAgentTree.cover(of: button, at: point, hit: hit(101, "feature.tap", CGSize(width: 337, height: 38)), in: playground) == .clear)
        // Its label, inside it.
        #expect(PhysicalAgentTree.cover(of: button, at: point, hit: hit(101, nil, CGSize(width: 120, height: 18)), in: playground) == .clear)
        // The application around it.
        #expect(PhysicalAgentTree.cover(of: button, at: point, hit: hit(101, nil, CGSize(width: 669, height: 951)), in: playground) == .clear)
        // An alert of the system's, or the other app.
        #expect(PhysicalAgentTree.cover(of: button, at: point, hit: hit(55, nil, CGSize(width: 270, height: 140)), in: playground) == .otherProcess(55))
        // An element of the same app that the tree does not put at the point.
        #expect(PhysicalAgentTree.cover(of: button, at: point, hit: hit(101, nil, CGSize(width: 60, height: 42)), in: playground) == .otherElement)
        // A key over a control: the key is in the tree at the point, and is neither in nor around the control.
        let key = playground.children[2].children[0]
        let covered = try PhysicalAgentTree.roots(json: Data(Self.tree.replacingOccurrences(
            of: #""frame":{"x":108,"y":320,"width":337,"height":34}"#, with: #""frame":{"x":0,"y":605,"width":337,"height":60}"#).utf8))[0]
        let field = covered.children[1]
        #expect(PhysicalAgentTree.cover(of: field, at: CGPoint(x: 30, y: 630), hit: hit(101, nil, key.frame!.size), in: covered) == .otherElement)
    }

    @Test("The display's context changes with a rotation or another screen, and is otherwise the same")
    func context() throws {
        let landscape = try Self.display(current: "rot90", id: 2, secondary: true)
        let first = try PhysicalAgentTree.context(udid: "00008160-001844641E280036", display: landscape)
        let again = try PhysicalAgentTree.context(udid: "00008160-001844641e280036", display: landscape)
        #expect(first == again)
        #expect(first.logicalWidth == 951 && first.logicalHeight == 669 && first.rotationDegrees == 90 && first.screenID == 2)
        #expect(UUID(uuidString: first.screenUUID) != nil)
        try first.validate()
        let portrait = try PhysicalAgentTree.context(udid: "00008160-001844641E280036",
                                                     display: Self.display(current: "rot0", id: 2, secondary: true))
        #expect(portrait != first && portrait.screenUUID == first.screenUUID && portrait.logicalWidth == 669)
        let outer = try PhysicalAgentTree.context(udid: "00008160-001844641E280036",
                                                  display: Self.display(current: "rot0", id: 1, secondary: false))
        #expect(outer.screenUUID != first.screenUUID && outer.screenID == 1)
    }

    /// An iPhone Duo's display report with one display active.
    static func display(current: String, id: UInt64, secondary: Bool) throws -> PhysicalDeviceDisplay {
        func panel(_ displayID: UInt64, primary: Bool, active: Bool, mode: (Double, Double)) -> RemoteXPCValue {
            .dictionary([
                "primary": .bool(primary), "active": .bool(active), "external": .bool(false), "displayId": .uint64(displayID),
                "uniqueId": .string(primary ? "987-654-321" : "123-456-789"),
                "nativeOrientation": .string("rot0"), "currentOrientation": .string(current),
                "currentMode": .dictionary(["size": .array([.double(mode.0), .double(mode.1)]), "preferredUIScale": .uint64(3)]),
            ])
        }
        let output: [String: RemoteXPCValue] = ["current": .bool(true), "displays": .array([
            panel(1, primary: true, active: !secondary, mode: (1206, 2622)),
            panel(2, primary: false, active: secondary, mode: (2007, 2853)),
        ])]
        _ = id
        return try PhysicalDeviceDisplay(response: ["CoreDevice.output": .dictionary(output)])
    }
}

@Suite("Physical agent keys")
struct PhysicalAgentKeyTests {
    @Test("Keys are sent in parts that end where focus can have moved and no key is held")
    func parts() {
        // "a", Return, a wait, "b": the field is asked again before "b".
        let events: [SelectedKeyboardPrimitive] = [.down(4), .up(4), .down(40), .up(40), .delay(0.3), .down(5), .up(5)]
        let parts = PhysicalAgentOwner.parts(events)
        #expect(parts.count == 2)
        #expect(parts[0].steps.map(\.code) == [4, 4, 40, 40])
        // The wait is added to the pause every device key step has after it.
        #expect(abs((parts[0].steps.last?.delayAfter ?? 0) - (PhysicalKeyStep(code: 40, pressed: false).delayAfter + 0.3)) < 0.0001)
        #expect(parts[1].steps.map(\.code) == [5, 5])
        // Plain text is one part, Shift included.
        let text: [SelectedKeyboardPrimitive] = [.down(225), .down(4), .up(4), .up(225), .down(5), .up(5)]
        #expect(PhysicalAgentOwner.parts(text).count == 1)
        // A shortcut ends a part only once its keys are up.
        let shortcut: [SelectedKeyboardPrimitive] = [.down(227), .down(4), .up(4), .up(227), .down(27), .up(27)]
        let split = PhysicalAgentOwner.parts(shortcut)
        #expect(split.count == 2)
        #expect(split[0].steps.count == 4 && split[1].steps.map(\.code) == [27, 27])
        // A wait before the first key belongs to the first part.
        let waiting = PhysicalAgentOwner.parts([.delay(0.2), .down(4), .up(4)])
        #expect(waiting.count == 1 && waiting[0].delayBefore == 0.2)
    }
}
