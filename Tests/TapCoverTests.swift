import Foundation
import Testing
@testable import AXe

/// The Playground's controls page scrolled so the Tap counter sits under the navigation bar, as read on
/// an iPhone 18 Pro simulator (iOS 27.3): a lookup at the counter's tap point finds the bar's heading.
/// A selector tap judges what the lookup found with scroll-until's rule (`AccessibilityTargetResolver.owns`).
@Suite("Selector tap cover")
struct TapCoverTests {
    private let roots: [AccessibilityElement]

    init() throws {
        roots = try Self.decode(
            """
            [ { "type": "Application", "pid": 7, "AXLabel": "AxePlayground",
                "frame": { "x": 0, "y": 0, "width": 402, "height": 874 },
                "children": [
                  { "type": "Group", "pid": 7, "AXUniqueId": "Duo Controls", "frame": { "x": 0, "y": 62, "width": 402, "height": 54 },
                    "children": [
                      { "type": "Heading", "pid": 7, "AXLabel": "Duo Controls",
                        "frame": { "x": 149, "y": 73.67, "width": 104, "height": 20.67 } } ] },
                  { "type": "ScrollArea", "pid": 7, "AXUniqueId": "feature.mainScroll",
                    "frame": { "x": 0, "y": 0, "width": 402, "height": 874 },
                    "children": [
                      { "type": "Button", "pid": 7, "AXUniqueId": "feature.tap", "AXLabel": "Tap counter",
                        "frame": { "x": 24, "y": 80, "width": 354, "height": 38 },
                        "children": [ { "type": "StaticText", "pid": 7, "AXLabel": "Tap counter",
                                        "frame": { "x": 160, "y": 90, "width": 82, "height": 18 } } ] },
                      { "type": "GenericElement", "pid": 7, "AXUniqueId": "feature.pad", "AXLabel": "Gesture pad",
                        "frame": { "x": 24, "y": 346, "width": 354, "height": 116 },
                        "children": [ { "type": "StaticText", "pid": 7, "AXUniqueId": "feature.padHelp",
                                        "AXLabel": "Gesture pad: tap, hold, drag, pinch and rotate",
                                        "frame": { "x": 54, "y": 395.67, "width": 294.33, "height": 17 } } ] } ] },
                  { "type": "Group", "pid": 7, "AXUniqueId": "PopoverDismissRegion", "AXLabel": "dismiss popup",
                    "frame": { "x": 0, "y": 0, "width": 402, "height": 874 } } ] } ]
            """)
    }

    private func element(_ id: String) throws -> AccessibilityElement {
        try #require(roots.flatMap { $0.flattened() }.first { $0.normalizedUniqueId == id || $0.normalizedLabel == id })
    }

    @Test("Content scrolled under the navigation bar is not reached: the lookup finds the bar's heading")
    func scrolledUnderTheBar() throws {
        let heading = try #require(roots[0].children?[0].children?.first)
        #expect(!AccessibilityTargetResolver.owns(try element("feature.tap"), hit: [heading]))
        #expect(AccessibilityTargetResolver.describe(heading) == "Heading 'Duo Controls'")
    }

    @Test("A lookup that finds the target, one of its parts or a container holding it reaches it")
    func reached() throws {
        let counter = try element("feature.tap")
        #expect(AccessibilityTargetResolver.owns(counter, hit: [counter]))
        #expect(AccessibilityTargetResolver.owns(counter, hit: [try #require(counter.children?.first)]))
        // The pad's help text is drawn on the pad; a lookup there finds the pad, which holds it.
        let help = try element("feature.padHelp")
        #expect(AccessibilityTargetResolver.owns(help, hit: [try element("feature.pad")]))
        #expect(AccessibilityTargetResolver.owns(help, hit: [try element("feature.mainScroll")]))
    }

    @Test("An element with an identifier is still itself a few points lower, as a row settling after a scroll is")
    func settlingRow() throws {
        let moved = try Self.decode(
            #"[ { "type": "Cell", "pid": 7, "AXUniqueId": "feature.tap", "AXLabel": "Tap counter", "frame": { "x": 24, "y": 86, "width": 354, "height": 38 } } ]"#)
        #expect(AccessibilityTargetResolver.owns(try element("feature.tap"), hit: moved))
        // Without an identifier, a label somewhere else is another element.
        let text = try Self.decode(
            #"[ { "type": "StaticText", "pid": 7, "AXLabel": "Tap counter", "frame": { "x": 160, "y": 300, "width": 82, "height": 18 } } ]"#)
        let title = try #require(try element("feature.tap").children?.first)
        #expect(!AccessibilityTargetResolver.owns(title, hit: text))
    }

    @Test("A popover's dismiss region over the page is in the way, as a held key's accent picker is")
    func dismissRegion() throws {
        #expect(!AccessibilityTargetResolver.owns(try element("feature.pad"), hit: [try element("PopoverDismissRegion")]))
    }

    @Test("Nothing accessible at the point means another view hides it")
    func nothingThere() throws {
        #expect(!AccessibilityTargetResolver.owns(try element("feature.tap"), hit: []))
    }

    @Test("Another app's alert over the point is in the way")
    func otherProcess() throws {
        let alert = try Self.decode(
            #"[ { "type": "Button", "pid": 99, "AXLabel": "Don’t Allow", "frame": { "x": 57, "y": 548, "width": 140, "height": 48 } } ]"#)
        #expect(!AccessibilityTargetResolver.owns(try element("feature.pad"), hit: alert))
    }

    @Test("A selector tap carries the element it aims at, and a cover is elementNotHittable that names it")
    func resolutionAndMessage() throws {
        let resolution = try AccessibilityTargetResolver.resolveTap(roots: roots, query: .id("feature.tap"))
        #expect(resolution.element?.normalizedUniqueId == "feature.tap")
        let named = CLIErrorMapping.failure(for: ElementResolutionError.covered(by: "Heading 'Duo Controls'"))
        #expect(named.code == "elementNotHittable")
        #expect(named.message.hasPrefix("Another element, Heading 'Duo Controls', is at the matched element's tap point"))
        #expect(named.message.contains("no input was sent"))
        let nothing = CLIErrorMapping.failure(for: ElementResolutionError.covered(by: nil))
        #expect(nothing.code == "elementNotHittable")
        #expect(nothing.message.hasPrefix("Nothing accessible is at the matched element's tap point"))
    }

    @Test("A point lookup's single element and a tree's array decode alike")
    func decodeBothShapes() throws {
        let single = Data(#"{ "type": "Button", "AXLabel": "One" }"#.utf8)
        let array = Data(#"[ { "type": "Button", "AXLabel": "One" }, { "type": "Button", "AXLabel": "Two" } ]"#.utf8)
        #expect(try AccessibilityFetcher.decodeElements(single).map(\.normalizedLabel) == ["One"])
        #expect(try AccessibilityFetcher.decodeElements(array).map(\.normalizedLabel) == ["One", "Two"])
    }

    private static func decode(_ json: String) throws -> [AccessibilityElement] {
        try JSONDecoder().decode([AccessibilityElement].self, from: Data(json.utf8))
    }
}
