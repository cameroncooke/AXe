import FBSimulatorControl
import Foundation
import Testing
@testable import AXe

/// Agent mode on a physical device: the pure parts. The tree shapes follow reads of the AXe Playground
/// on an iPhone Duo (iOS 27.3) on 2 December 2026; process numbers and names are invented.
@Suite("Physical scroll-until visibility")
struct PhysicalScrollUntilVisibilityTests {
    /// A row whose centre a toolbar of the same app also covers, in another branch of the tree.
    static let tree = #"""
    [{"type":"Application","AXLabel":"Playground","pid":101,"frame":{"x":0,"y":0,"width":669,"height":951},"children":[
       {"type":"Group","pid":101,"frame":{"x":0,"y":0,"width":669,"height":951},"children":[
          {"type":"Button","AXUniqueId":"row.target","AXLabel":"Target row","pid":101,"enabled":true,
           "frame":{"x":20,"y":880,"width":600,"height":44},"children":[]}]},
       {"type":"Group","AXUniqueId":"toolbar","pid":101,"frame":{"x":0,"y":860,"width":669,"height":91},"children":[]}]}]
    """#

    static func visible(hit: PhysicalAgentHit?) async throws -> Bool {
        let json = Data(tree.utf8)
        let snapshot = PhysicalAccessibilitySnapshot(json: json,
            roots: try JSONDecoder().decode([AccessibilityElement].self, from: json),
            display: try PhysicalAgentTreeTests.display(current: "rot0", id: 2, secondary: true))
        return try await PhysicalAccessibilityCommands.visible(.id("row.target"), in: snapshot) { _, _ in hit }
    }

    @Test("A row under another branch's toolbar is not visible until the device finds the row at its centre")
    func overlappedTarget() async throws {
        #expect(try await Self.visible(hit: PhysicalAgentHit(pid: 101, identifier: "toolbar",
            frame: CGRect(x: 0, y: 860, width: 669, height: 91))) == false)
        #expect(try await Self.visible(hit: PhysicalAgentHit(pid: 101, identifier: "row.target",
            frame: CGRect(x: 20, y: 880, width: 600, height: 44))))
        #expect(try await Self.visible(hit: PhysicalAgentHit(pid: 202, identifier: nil,
            frame: CGRect(x: 0, y: 0, width: 669, height: 951))) == false)
    }
}

@Suite("Physical selector choice")
struct PhysicalSelectorChoiceTests {
    /// A device's flat tree: a caption and a button that share a label, and two buttons that share another.
    static let tree = #"""
    [{"type":"Application","AXLabel":"Playground","pid":101,"frame":{"x":0,"y":0,"width":669,"height":951},"children":[
       {"type":"StaticText","AXLabel":"Reset","pid":101,"frame":{"x":20,"y":100,"width":200,"height":20},"children":[]},
       {"type":"Button","AXLabel":"Reset","pid":101,"enabled":true,"frame":{"x":20,"y":200,"width":200,"height":44},"children":[]},
       {"type":"Button","AXLabel":"Same","pid":101,"enabled":true,"frame":{"x":20,"y":300,"width":200,"height":44},"children":[]},
       {"type":"Button","AXLabel":"Same","pid":101,"enabled":true,"frame":{"x":20,"y":400,"width":200,"height":44},"children":[]}]}]
    """#

    static func visible(_ label: String) async throws -> Bool {
        let json = Data(tree.utf8)
        let snapshot = PhysicalAccessibilitySnapshot(json: json,
            roots: try JSONDecoder().decode([AccessibilityElement].self, from: json),
            display: try PhysicalAgentTreeTests.display(current: "rot0", id: 2, secondary: true))
        return try await PhysicalAccessibilityCommands.visible(.label(label), in: snapshot) { _, _ in nil }
    }

    @Test("A label that a caption and one control share means the control, as on a simulator")
    func controlOverCaption() async throws {
        #expect(try await Self.visible("Reset"))
    }

    @Test("A label two controls share is refused with the simulator's error, and one nothing has is not found")
    func twoControls() async throws {
        await #expect(throws: ElementResolutionError.self) { try await Self.visible("Same") }
        #expect(try await Self.visible("Missing") == false)
    }
}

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
    }

    /// A list as a device reports it: flat, each row a title and a Delete button, in either order.
    static func list(_ rows: [String], buttonFirst: Bool) -> String {
        var elements = [#"{"type":"StaticText","AXLabel":"Inbox","pid":7,"frame":{"x":20,"y":40,"width":200,"height":30},"children":[]}"#]
        for (index, title) in rows.enumerated() {
            let y = 100 + index * 60
            let text = #"{"type":"StaticText","AXLabel":"\#(title)","pid":7,"frame":{"x":20,"y":\#(y + 10),"width":200,"height":20},"children":[]}"#
            let button = #"{"type":"Button","AXLabel":"Delete","pid":7,"enabled":true,"frame":{"x":300,"y":\#(y),"width":80,"height":44},"children":[]}"#
            elements += buttonFirst ? [button, text] : [text, button]
        }
        return #"[{"type":"Application","AXLabel":"Mail","pid":7,"frame":{"x":0,"y":0,"width":402,"height":874},"children":[\#(elements.joined(separator: ","))]}]"#
    }

    static func deletes(_ json: String) throws -> [FBSimulatorAXNode] {
        func all(_ node: FBSimulatorAXNode) -> [FBSimulatorAXNode] { [node] + node.children.flatMap(all) }
        return all(try PhysicalAgentTree.roots(json: Data(json.utf8))[0]).filter { $0.label == "Delete" }
    }

    @Test("A list that scrolls by one row does not hand a button's identity to the next row's button", arguments: [true, false])
    func scrolledList(buttonFirst: Bool) throws {
        let before = try Self.deletes(Self.list(["A", "B"], buttonFirst: buttonFirst))
        let after = try Self.deletes(Self.list(["B", "C"], buttonFirst: buttonFirst))
        // The same places hold other rows now: same label, same frame, another identity.
        #expect(before[0].frame == after[0].frame && before[0].nativeIdentity != after[0].nativeIdentity)
        #expect(before[1].nativeIdentity != after[1].nativeIdentity)
        // Row B's button is the same button wherever its row went.
        #expect(before[1].nativeIdentity == after[0].nativeIdentity)
        // And a read of the same screen gives the same identities again.
        #expect(try Self.deletes(Self.list(["A", "B"], buttonFirst: buttonFirst)).map(\.nativeIdentity) == before.map(\.nativeIdentity))
    }

    @Test("Cards whose titles are further off than a row scroll without handing on a button's identity")
    func scrolledCards() throws {
        // Each card: a title, a gap of 20 points, then an unlabelled Delete button. No text is in the
        // button's row or directly above it, so the buttons are told apart by place, on this screen only.
        func cards(_ titles: [String]) throws -> [FBSimulatorAXNode] {
            var elements: [String] = []
            for (index, title) in titles.enumerated() {
                let y = 100 + index * 200
                elements.append(#"{"type":"StaticText","AXLabel":"\#(title)","pid":7,"frame":{"x":20,"y":\#(y),"width":200,"height":20},"children":[]}"#)
                elements.append(#"{"type":"Button","AXLabel":"Delete","pid":7,"enabled":true,"frame":{"x":20,"y":\#(y + 40),"width":80,"height":44},"children":[]}"#)
            }
            return try Self.deletes(#"[{"type":"Application","AXLabel":"Cards","pid":7,"frame":{"x":0,"y":0,"width":402,"height":874},"children":[\#(elements.joined(separator: ","))]}]"#)
        }
        let before = try cards(["A", "B"]), after = try cards(["B", "C"])
        #expect(before[0].frame == after[0].frame)
        #expect(Set(before.map(\.nativeIdentity)).isDisjoint(with: Set(after.map(\.nativeIdentity))))
        #expect(try cards(["A", "B"]).map(\.nativeIdentity) == before.map(\.nativeIdentity))
    }

    @Test("Within an action an element is found again after the text beside it changed")
    func sameElement() throws {
        func screen(_ percent: String) throws -> FBSimulatorAXNode {
            try PhysicalAgentTree.roots(json: Data(#"""
            [{"type":"Application","AXLabel":"Volume","pid":7,"frame":{"x":0,"y":0,"width":402,"height":874},"children":[
              {"type":"StaticText","AXLabel":"\#(percent)","pid":7,"frame":{"x":320,"y":110,"width":60,"height":20},"children":[]},
              {"type":"Slider","AXUniqueId":"volume","AXLabel":"Volume","pid":7,"frame":{"x":20,"y":100,"width":280,"height":40},"children":[]}]}]
            """#.utf8))[0]
        }
        func slider(_ root: FBSimulatorAXNode) -> FBSimulatorAXNode {
            func all(_ node: FBSimulatorAXNode) -> [FBSimulatorAXNode] { [node] + node.children.flatMap(all) }
            return all(root).first { $0.type == "Slider" }!
        }
        let before = try screen("25%"), after = try screen("75%")
        // The drag changed the label beside the slider, and with it the slider's identity.
        #expect(slider(before).nativeIdentity != slider(after).nativeIdentity)
        #expect(PhysicalAgentTree.again(slider(before), in: after)?.label == "Volume")
        // Moved, it is not the same element; nor is one of two that are alike.
        let moved = try PhysicalAgentTree.roots(json: Data(#"""
        [{"type":"Application","AXLabel":"Volume","pid":7,"frame":{"x":0,"y":0,"width":402,"height":874},"children":[
          {"type":"Slider","AXUniqueId":"volume","AXLabel":"Volume","pid":7,"frame":{"x":20,"y":300,"width":280,"height":40},"children":[]}]}]
        """#.utf8))[0]
        #expect(PhysicalAgentTree.again(slider(before), in: moved) == nil)
    }

    @Test("Controls with nothing to tell them apart are named by their place")
    func twins() throws {
        let twins = try PhysicalAgentTree.roots(json: Data(#"""
        [{"type":"Application","AXLabel":"Twins","pid":7,"frame":{"x":0,"y":0,"width":100,"height":100},"children":[
          {"type":"Button","AXLabel":"Delete","pid":7,"frame":{"x":0,"y":0,"width":10,"height":10},"children":[]},
          {"type":"Button","AXLabel":"Delete","pid":7,"frame":{"x":0,"y":20,"width":10,"height":10},"children":[]}]}]
        """#.utf8))[0].children[0]
        let ids = twins.children.compactMap { $0.nativeIdentity?.objectID }
        #expect(ids.count == 2 && Set(ids).count == 2 && ids.allSatisfy { $0 > 0 })
        // The place is part of the name, so a twin that takes another's place takes its identity: the
        // ref holds for the screen it was captured on, which the fingerprint and frame checks keep it to.
        let one = try PhysicalAgentTree.roots(json: Data(#"""
        [{"type":"Application","AXLabel":"Twins","pid":7,"frame":{"x":0,"y":0,"width":100,"height":100},"children":[
          {"type":"Button","AXLabel":"Delete","pid":7,"frame":{"x":0,"y":20,"width":10,"height":10},"children":[]}]}]
        """#.utf8))[0].children[0]
        #expect(one.children[0].nativeIdentity != twins.children[1].nativeIdentity)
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
        // A flat tree lists a button's own title beside it: text inside the button that says what its
        // label says is the button's. A picture there, or other text, may be a control of its own.
        func flat(_ inner: String) throws -> FBSimulatorAXNode {
            try PhysicalAgentTree.roots(json: Data(#"""
            [{"type":"Application","AXLabel":"Flat","pid":9,"frame":{"x":0,"y":0,"width":400,"height":800},"children":[
              {"type":"Button","AXLabel":"Play, 3 minutes","pid":9,"frame":{"x":20,"y":100,"width":300,"height":60},"children":[]},
              \#(inner)]}]
            """#.utf8))[0].children[0]
        }
        let title = try flat(#"{"type":"StaticText","AXLabel":"Play","pid":9,"frame":{"x":120,"y":120,"width":80,"height":20},"children":[]}"#)
        let middle = CGPoint(x: 170, y: 130)
        #expect(PhysicalAgentTree.cover(of: title.children[0], at: middle,
            hit: PhysicalAgentHit(pid: 9, identifier: nil, frame: CGRect(x: 0, y: 0, width: 80, height: 20)), in: title) == .clear)
        let picture = try flat(#"{"type":"Image","AXLabel":"Play","pid":9,"frame":{"x":120,"y":120,"width":80,"height":20},"children":[]}"#)
        #expect(PhysicalAgentTree.cover(of: picture.children[0], at: middle,
            hit: PhysicalAgentHit(pid: 9, identifier: nil, frame: CGRect(x: 0, y: 0, width: 80, height: 20)), in: picture) == .otherElement)
        let other = try flat(#"{"type":"StaticText","AXLabel":"Delete","pid":9,"frame":{"x":120,"y":120,"width":80,"height":20},"children":[]}"#)
        #expect(PhysicalAgentTree.cover(of: other.children[0], at: middle,
            hit: PhysicalAgentHit(pid: 9, identifier: nil, frame: CGRect(x: 0, y: 0, width: 80, height: 20)), in: other) == .otherElement)
        // The trace line of that refusal names what the device found and that the tree has no such element.
        let line = PhysicalAgentTree.coverTrace(of: other.children[0], at: middle,
            hit: PhysicalAgentHit(pid: 9, identifier: "glass", frame: CGRect(x: 0, y: 0, width: 90, height: 20)), in: other, result: .otherElement)
        #expect(line == "otherElement at (170.0, 130.0); target Button id none frame (20.0, 100.0, 300.0, 60.0); "
            + "the device found pid 9 id glass frame (0.0, 0.0, 90.0, 20.0); in the tree that is no element")
        // Two buttons of one size at one place cannot be told apart: refused.
        let stacked = try flat(#"{"type":"Button","AXLabel":"Other","pid":9,"frame":{"x":20,"y":100,"width":300,"height":60},"children":[]}"#)
        #expect(PhysicalAgentTree.cover(of: stacked.children[0], at: middle,
            hit: PhysicalAgentHit(pid: 9, identifier: nil, frame: CGRect(x: 0, y: 0, width: 300, height: 60)), in: stacked) == .otherElement)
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
        #expect(parts[0].events.keyCodes == [4, 4, 40, 40])
        // The wait follows the part's last key; the device spaces keys sent back to back itself.
        #expect(parts[0].events.last == .delay(0.3))
        #expect(parts[1].events.keyCodes == [5, 5])
        // Plain text is one part, Shift included.
        let text: [SelectedKeyboardPrimitive] = [.down(225), .down(4), .up(4), .up(225), .down(5), .up(5)]
        #expect(PhysicalAgentOwner.parts(text).count == 1)
        // A shortcut ends a part only once its keys are up.
        let shortcut: [SelectedKeyboardPrimitive] = [.down(227), .down(4), .up(4), .up(227), .down(27), .up(27)]
        let split = PhysicalAgentOwner.parts(shortcut)
        #expect(split.count == 2)
        #expect(split[0].events.keyCodes.count == 4 && split[1].events.keyCodes == [27, 27])
        // The field is asked again every `interval` keys, as --focus-check-interval asks.
        let letters: [SelectedKeyboardPrimitive] = [.down(4), .up(4), .down(5), .up(5), .down(6), .up(6)]
        #expect(PhysicalAgentOwner.parts(letters, interval: 1).count == 3)
        #expect(PhysicalAgentOwner.parts(letters, interval: 2).map { $0.events.keyCodes.count } == [4, 2])
        // Shift held across the letters is let go for the check and pressed again after it.
        let shifted: [SelectedKeyboardPrimitive] = [.down(225), .down(4), .up(4), .down(5), .up(5), .up(225)]
        let checked = PhysicalAgentOwner.parts(shifted, interval: 1)
        #expect(checked.count == 2)
        #expect(checked[0].events.keyCodes == [225, 4, 4, 225] && checked[0].events.last == .keyboard(direction: .up, keyCode: 225))
        #expect(checked[1].events.keyCodes == [225, 5, 5, 225] && checked[1].events.first == .keyboard(direction: .down, keyCode: 225))
        // A wait before the first key belongs to the first part.
        let waiting = PhysicalAgentOwner.parts([.delay(0.2), .down(4), .up(4)])
        #expect(waiting.count == 1 && waiting[0].delayBefore == 0.2)
    }
}
