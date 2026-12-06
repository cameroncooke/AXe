import Foundation
import FBSimulatorControl
import Testing
@testable import AXe

/// The Home screen on iOS 27.3: a point between icons answers with the page's icon container
/// as an unnamed full-screen Group, where the tree lists that page as a Button of no size.
@Suite("A swipe start on a container the tree lists differently")
struct AgentModeSwipeStartTests {
    private typealias Frame = AXNodeFixture.Frame
    private let screen = Frame(x: 0, y: 0, width: 402, height: 874)
    private let start = CGPoint(x: 286, y: 437)

    @Test("The hit stands for the one node with the same children, inside the chosen area")
    func pageContainer() throws {
        let fixture = try home()
        let chain = try #require(AgentModePathIdentityPolicy.containerChain(hit: fixture.hit, start: start, roots: fixture.roots))
        // Application, the icons area, then the second page.
        #expect(chain == [0, 1, 6])
        #expect(fixture.roots[0].children[0].identifier == "Home screen icons")
        // The hit itself is not in the tree, which is what the ordinary check refuses.
        let snapshot = try AgentModeSnapshot(roots: fixture.roots, nativeIdentityMetadata: .init(complete: true), context: context())
        #expect(throws: AgentModeFailure.self) {
            try AgentModePathIdentityPolicy.ancestorChain(hit: fixture.hit, area: fixture.roots[0].children[0],
                roots: fixture.roots, snapshot: snapshot, usingNativeIdentity: false)
        }
    }

    @Test("Children that differ, repeat or have no names are no evidence",
          arguments: ["moved", "fewer", "reordered", "duplicated", "unnamed", "namedHit", "outside", "otherProcess"])
    func refusals(change: String) throws {
        var hitChildren = icons(["Fitness", "Watch"], x: 28)
        var pages = [page(icons(["Maps", "Photos"], x: 28)), page(icons(["Fitness", "Watch"], x: 28))]
        var hit = node("Group", label: "", frame: screen, children: hitChildren)
        var point = start
        switch change {
        case "moved": hitChildren[1].frame?.x += 1; hit.children = hitChildren
        case "fewer": hit.children = [hitChildren[0]]
        case "reordered": hit.children = hitChildren.reversed()
        case "duplicated": pages.append(page(icons(["Fitness", "Watch"], x: 28)))
        case "unnamed":
            let blank = [node("Group", frame: screen), node("Group", frame: screen)]
            hit.children = blank; pages[1] = page(blank)
        case "namedHit": hit.label = "Dock"
        case "outside": point = CGPoint(x: 500, y: 437)
        default: hit.pid = 99
        }
        let roots = try AXNodeFixture.decode([node("Application", frame: screen, children: [
            node("Group", id: "Home screen icons", frame: screen, children: pages)])])
        #expect(AgentModePathIdentityPolicy.containerChain(hit: try hit.decoded(), start: point, roots: roots) == nil)
    }

    @Test("A start no read can place says whether another process draws there")
    func unreadableStart() {
        let foreign = AgentModePathIdentityPolicy.unreadableStart(ownerPID: 53047, expectedPID: 52902)
        #expect(foreign.code == "swipeStartForeign" && foreign.message.contains("nothing was sent"))
        for owner in [52902, 0, nil] as [Int32?] {
            let failure = AgentModePathIdentityPolicy.unreadableStart(ownerPID: owner, expectedPID: 52902)
            #expect(failure.code == "swipePointNotReady" && failure.message.contains("nothing was sent"))
        }
    }

    private func home() throws -> (roots: [FBSimulatorAXNode], hit: FBSimulatorAXNode) {
        let second = icons(["Fitness", "Watch", "Reminders"], x: 28)
        let roots = try AXNodeFixture.decode([node("Application", frame: screen, children: [
            node("Group", id: "Home screen icons", frame: screen, children: [
                page(icons(["Maps", "Photos", "Siri"], x: -374)), page(second)])])])
        return (roots, try node("Group", label: "", frame: screen, children: second).decoded())
    }

    private func page(_ children: [AXNodeFixture]) -> AXNodeFixture {
        node("Button", frame: Frame(x: 0, y: 0, width: 0, height: 0), children: children)
    }

    private func icons(_ names: [String], x: Double) -> [AXNodeFixture] {
        names.enumerated().map { offset, name in
            node("Button", id: name, label: name, frame: Frame(x: x + Double(offset) * 92, y: 389, width: 68, height: 90))
        }
    }

    private func node(_ type: String, id: String? = nil, label: String? = nil, frame: Frame,
                      children: [AXNodeFixture] = []) -> AXNodeFixture {
        AXNodeFixture(type: type, identifier: id, label: label, frame: frame, pid: 52902, focused: false, enabled: true,
            hidden: false, children: children)
    }

    private func context() throws -> SelectedHIDContext {
        try .fixture(boot: "boot", screenID: 1, screenUUID: "DF1FB281-4CCC-4A62-88D3-635D18FAD832", width: 402,
            height: 874, rotation: 0, pixelWidth: 1206, pixelHeight: 2622, pose: "open")
    }
}
