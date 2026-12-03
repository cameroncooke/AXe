import CryptoKit
import FBSimulatorControl
import Foundation

/// A physical device's screen in the terms agent mode works in.
///
/// A device read is a new tree every time: the device numbers its elements afresh in each one, so an
/// element's number from one read means nothing in the next (measured on an iPhone Duo and an iPad,
/// iOS 27: the two pushes of a single read already differ). A ref therefore names an element by what
/// it is: its type, identifier and label. That stays the same when the screen scrolls or a keyboard
/// comes up, where a position in the tree would not: a device lists only what is on screen, so every
/// position shifts.
///
/// A control is named as well by the text beside it: the labels of the text elements in its row, or,
/// when its row has none, of the nearest text above it. A list that scrolls by exactly one row puts
/// the next row's "Delete" button at the same place with the same label, and the visible fingerprint,
/// which leaves ordinary text out, does not change: named by its label alone, the old ref would act on
/// the new row. Named with its row's title, the old ref's button is found where its row went, or not
/// at all. Controls that still share a name are told apart by their place on screen, and their names
/// take in every piece of text the app shows: cards whose titles sit further from their buttons than
/// a row would scroll to the same places with the same labels, and only the titles say so. Such a ref
/// holds for the screen it was captured on and ends when any of its text changes.
///
/// This is a judgement from geometry, since a device's tree does not say which text belongs to which
/// control. A control that is the only one of its name on screen, with no text in its row or directly
/// above it, is not protected by it; nor is a simulator's ref against a list that reuses its cells.
///
/// An identity is for finding a ref's element in a later read. Within one action the element is also
/// known by what it says of itself and where it is (`same`): a slider beside a label that shows its
/// value has a new name after its own drag, and is still the slider at that place.
enum PhysicalAgentTree {
    /// The applications of a device read, each element with its identity.
    /// `scrollAreas` is false for a plain read, which keeps the tree's own shape.
    static func roots(json: Data, scrollAreas: Bool = true) throws -> [FBSimulatorAXNode] {
        guard let applications = try JSONSerialization.jsonObject(with: json) as? [[String: Any]] else {
            throw CLIOutputFailure(code: "treeUnavailable", message: "The device accessibility tree was not a list of applications.")
        }
        let named = applications.map { application -> [String: Any] in
            let whole = scrollAreas ? withScrollArea(application) : application
            var texts: [(label: String, frame: CGRect)] = []
            collectTexts(whole, into: &texts)
            var names: [String: Int] = [:]
            count(whole, texts: texts, into: &names)
            var seen: [String: Int] = [:]
            let everyText = texts.map(\.label).joined(separator: "\u{1f}")
            return withIdentity(whole, pid: (application["pid"] as? NSNumber)?.int32Value ?? 0, texts: texts, everyText: everyText,
                                counts: names, seen: &seen)
        }
        return try JSONDecoder().decode([FBSimulatorAXNode].self, from: JSONSerialization.data(withJSONObject: named))
    }

    private static func frame(_ element: [String: Any]) -> CGRect? {
        guard let frame = element["frame"] as? [String: Any],
              let x = (frame["x"] as? NSNumber)?.doubleValue, let y = (frame["y"] as? NSNumber)?.doubleValue,
              let width = (frame["width"] as? NSNumber)?.doubleValue, let height = (frame["height"] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func collectTexts(_ element: [String: Any], into texts: inout [(label: String, frame: CGRect)]) {
        if element["type"] as? String == "StaticText", let label = element["AXLabel"] as? String, !label.isEmpty,
           let frame = frame(element) {
            texts.append((label, frame))
        }
        for child in element["children"] as? [[String: Any]] ?? [] { collectTexts(child, into: &texts) }
    }

    /// An element's name: its type, identifier and label, and for a control the text beside it.
    private static func name(_ element: [String: Any], texts: [(label: String, frame: CGRect)]) -> String {
        let type = element["type"] as? String ?? ""
        var name = [type, element["AXUniqueId"] as? String ?? "", element["AXLabel"] as? String ?? ""].joined(separator: "\u{1f}")
        // Text names itself, and a container's frame takes in every row.
        guard !["StaticText", "Application", "ScrollView"].contains(type),
              (element["children"] as? [[String: Any]] ?? []).isEmpty, let frame = frame(element) else { return name }
        let ordered = beside(frame, texts: texts)
        if !ordered.isEmpty {
            name += "\u{1e}beside\u{1e}" + ordered.map(\.label).joined(separator: "\u{1f}")
        }
        return name
    }

    /// The text a control at `frame` is named by, in reading order: the text in its row, or failing
    /// that the text it sits directly under.
    static func beside(_ frame: CGRect, texts: [(label: String, frame: CGRect)]) -> [(label: String, frame: CGRect)] {
        var beside = texts.filter { text in
            let shared = min(frame.maxY, text.frame.maxY) - max(frame.minY, text.frame.minY)
            return shared >= 0.5 * min(frame.height, text.frame.height)
        }
        if beside.isEmpty {
            // No text in its row: the text it sits directly under, as a card's buttons sit under its
            // title. Only text that close: a paragraph further up the page says nothing about the control,
            // and taking it in would end the control's ref whenever that paragraph changed.
            let above = texts.filter { $0.frame.maxY <= frame.minY + 1 && $0.frame.maxX > frame.minX && $0.frame.minX < frame.maxX }
            if let nearest = above.max(by: { $0.frame.maxY < $1.frame.maxY }), frame.minY - nearest.frame.maxY <= 12 {
                beside = [nearest]
            }
        }
        return beside.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
    }

    /// What a control's identity holds besides its own type, identifier and label, read from a projected
    /// application: the text it is named by (`beside`), and whether that still leaves it one of several
    /// alike, which only its place and every text on screen then tell apart. Nil for an element the
    /// identity names by itself alone: text, a container or one with no frame.
    static func namedBy(_ node: FBSimulatorAXNode, in application: FBSimulatorAXNode)
        -> (texts: [(label: String, frame: CGRect)], byPlace: Bool)? {
        func all(_ element: FBSimulatorAXNode) -> [FBSimulatorAXNode] { [element] + element.children.flatMap(all) }
        let nodes = all(application)
        let texts: [(label: String, frame: CGRect)] = nodes.compactMap { element in
            guard element.type == "StaticText", let label = element.label, !label.isEmpty, let frame = element.frame,
                  frame.width > 0, frame.height > 0 else { return nil }
            return (label, frame)
        }
        func key(_ element: FBSimulatorAXNode) -> String? {
            guard !["StaticText", "Application", "ScrollView"].contains(element.type ?? ""), element.children.isEmpty,
                  let frame = element.frame, frame.width > 0, frame.height > 0 else { return nil }
            return [element.type ?? "", element.identifier ?? "", element.label ?? ""].joined(separator: "\u{1f}") + "\u{1e}"
                + beside(frame, texts: texts).map(\.label).joined(separator: "\u{1f}")
        }
        guard let mine = key(node), let frame = node.frame else { return nil }
        return (beside(frame, texts: texts), nodes.filter { key($0) == mine }.count > 1)
    }

    private static func count(_ element: [String: Any], texts: [(label: String, frame: CGRect)], into counts: inout [String: Int]) {
        counts[name(element, texts: texts), default: 0] += 1
        for child in element["children"] as? [[String: Any]] ?? [] { count(child, texts: texts, into: &counts) }
    }

    private static func withIdentity(_ element: [String: Any], pid inherited: Int32, texts: [(label: String, frame: CGRect)],
                                     everyText: String, counts: [String: Int], seen: inout [String: Int]) -> [String: Any] {
        var element = element
        let pid = (element["pid"] as? NSNumber)?.int32Value ?? inherited
        var name = name(element, texts: texts)
        if counts[name, default: 0] > 1, let frame = frame(element) {
            // Still one of several: its place on screen tells it from the others, for this screen only,
            // and "this screen" is every piece of text on it.
            name += "\u{1e}at\u{1e}" + [frame.minX, frame.minY, frame.width, frame.height].map { String(format: "%.1f", $0) }.joined(separator: ",")
            if element["type"] as? String != "StaticText" { name += "\u{1e}among\u{1e}" + everyText }
        }
        let occurrence = seen[name, default: 0]
        seen[name] = occurrence + 1
        if pid > 0 {
            element["nativeIdentity"] = ["pid": NSNumber(value: pid), "objectID": String(identity(name: name, occurrence: occurrence))] as [String: Any]
        }
        if let children = element["children"] as? [[String: Any]] {
            var named: [[String: Any]] = []
            for child in children {
                named.append(withIdentity(child, pid: pid, texts: texts, everyText: everyText, counts: counts, seen: &seen))
            }
            element["children"] = named
        }
        return element
    }

    /// Whether two elements of two reads are one element by what each says of itself: its type, process,
    /// identifier, label and place. For the reads of a single action, where the text beside a control
    /// may be changed by the action itself.
    static func same(_ one: FBSimulatorAXNode, _ other: FBSimulatorAXNode) -> Bool {
        one.type == other.type && one.pid == other.pid && one.identifier == other.identifier
            && one.label == other.label && one.frame != nil && one.frame == other.frame
    }

    /// The element of a later read of the same action: the one with its identity, or failing that the
    /// only one that is the `same`.
    static func again(_ element: FBSimulatorAXNode, in root: FBSimulatorAXNode) -> FBSimulatorAXNode? {
        func all(_ node: FBSimulatorAXNode) -> [FBSimulatorAXNode] { [node] + node.children.flatMap(all) }
        let nodes = all(root)
        if let identity = element.nativeIdentity, let found = nodes.first(where: { $0.nativeIdentity == identity }) { return found }
        let alike = nodes.filter { same($0, element) }
        return alike.count == 1 ? alike[0] : nil
    }

    /// A positive number for an element's name and which of the elements with that name it is: FNV-1a.
    static func identity(name: String, occurrence: Int) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ byte: UInt8) {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        for byte in name.utf8 { mix(byte) }
        mix(0xff)
        var number = UInt64(occurrence)
        for _ in 0..<8 {
            mix(UInt8(number & 0xff))
            number >>= 8
        }
        return hash == 0 ? 1 : hash
    }

    /// The application with its elements inside one scroll area.
    ///
    /// A device's tree is the list of an app's accessibility elements and nothing else: the views that
    /// hold them, scroll views included, are not in it (iPhone Duo and iPad Pro, iOS 27: 20 elements,
    /// all children of the application, where the simulator's tree of the same screen has 316 with
    /// the scroll views among them). An agent swipes inside a scroll area by its ref, so the device's
    /// capture gets one area per application: the rectangle its elements cover. A swipe there scrolls
    /// whatever scrolls under its middle, as a finger's would. An application that reports containers
    /// of its own is left as it came.
    static func withScrollArea(_ application: [String: Any]) -> [String: Any] {
        guard let children = application["children"] as? [[String: Any]], !children.isEmpty,
              children.allSatisfy({ ($0["children"] as? [[String: Any]] ?? []).isEmpty }) else { return application }
        var area: CGRect?
        for child in children {
            guard let frame = child["frame"] as? [String: Any],
                  let x = (frame["x"] as? NSNumber)?.doubleValue, let y = (frame["y"] as? NSNumber)?.doubleValue,
                  let width = (frame["width"] as? NSNumber)?.doubleValue, let height = (frame["height"] as? NSNumber)?.doubleValue,
                  width > 0, height > 0 else { continue }
            let rect = CGRect(x: x, y: y, width: width, height: height)
            area = area.map { $0.union(rect) } ?? rect
        }
        guard let area, area.width >= 2, area.height >= 2 else { return application }
        var holder: [String: Any] = [
            "type": "ScrollView", "role": "AXScrollArea", "role_description": "scroll area",
            "enabled": true, "hidden": false, "focused": false,
            "frame": ["x": Double(area.minX), "y": Double(area.minY), "width": Double(area.width), "height": Double(area.height)],
            "children": children,
        ]
        if let pid = application["pid"] { holder["pid"] = pid }
        var application = application
        application["children"] = [holder]
        return application
    }

    /// The application a request keeps to: the one it names, or the first on screen, which is the
    /// frontmost (the left half's in an iPhone Duo's split view, the front window's on an iPad).
    static func application(in roots: [FBSimulatorAXNode], pid: Int32?) throws -> FBSimulatorAXNode {
        let applications = roots.filter { ($0.pid ?? 0) > 0 }
        if let pid {
            guard let named = applications.first(where: { $0.pid == pid }) else {
                throw AgentModeFailure("contextChanged", "The app this snapshot belongs to is no longer on screen, so nothing was sent. Refs never carry over to another app: run describe-ui --agent and act from that capture.")
            }
            return named
        }
        guard let first = applications.first else {
            throw AgentModeFailure("processEvidenceMissing", "AXe could not confirm which app owns the screen, so nothing was sent. The app may still be launching: run describe-ui --agent again.")
        }
        return first
    }

    /// The display a device read was made on, as the context every agent check compares. A fold, a
    /// rotation or another display mode gives another context, and a capture's refs stop there.
    static func context(udid: String, display: PhysicalDeviceDisplay) throws -> SelectedHIDContext {
        let width = try display.width, height = try display.height
        let rotation = try display.interfaceDegrees
        let scale = display.uiScale
        let quarterTurn = rotation == 90 || rotation == 270
        let name = "axe-device-display|\(udid.uppercased())|\(display.hidTarget)"
        var bytes = Array(SHA256.hash(data: Data(name.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let uuid = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let pose = SHA256.hash(data: try encoder.encode(display)).map { String(format: "%02x", $0) }.joined()
        guard let target = UInt32(exactly: display.hidTarget) else {
            throw AgentModeFailure.missingContext
        }
        let context = SelectedHIDContext(bootIdentity: "device:" + udid.uppercased(), screenID: target,
            screenUUID: uuid.uuidString, logicalWidth: width, logicalHeight: height, rotationDegrees: rotation,
            nativePixelWidth: (quarterTurn ? height : width) * scale,
            nativePixelHeight: (quarterTurn ? width : height) * scale, scale: scale, poseRevision: pose)
        try context.validate()
        return context
    }

    /// What a live lookup at a point says about a target the tree puts there.
    enum Cover: Equatable {
        /// The device finds the target, something inside it, or something it is inside.
        case clear
        /// Another process answers at the point: an alert, another app's window, the system keyboard.
        case otherProcess(Int32)
        /// An element of the same app that is not the target, inside it or around it.
        case otherElement
    }

    /// Judges a live lookup against the tree. The device reports a looked-up element's frame from its
    /// app's own pane or window, so the element is found in the tree by its size and identifier among
    /// the elements that contain the point, and the judgement is made there. The target itself, an
    /// element inside it or one around it is the target's. So is text that lies wholly inside the
    /// target's frame and says what the target's label says: a device's tree is flat, and a button's
    /// own title is often its sibling there. Anything else covers it. When several elements of the tree could be the one the
    /// device found, every one of them must be the target's: two buttons of one size at one place
    /// cannot be told apart, and the tap is refused. A lookup that finds nothing is clear: nothing
    /// accessible is over the point.
    static func cover(of target: FBSimulatorAXNode, at point: CGPoint, hit: PhysicalAgentHit?,
                      in application: FBSimulatorAXNode) -> Cover {
        guard let hit else { return .clear }
        let owner = target.pid ?? application.pid ?? 0
        guard hit.pid == owner else { return .otherProcess(hit.pid) }
        guard let targetIdentity = target.nativeIdentity else { return .clear }
        // Every chain from the application down to an element that has the looked-up element's size and
        // identifier and contains the point.
        var matches: [[FBSimulatorAXNode]] = []
        func visit(_ node: FBSimulatorAXNode, chain: [FBSimulatorAXNode]) {
            let chain = chain + [node]
            if let frame = node.frame, frame.contains(point), same(frame.size, hit.frame.size),
               (node.identifier ?? "") == (hit.identifier ?? "") {
                matches.append(chain)
            }
            for child in node.children { visit(child, chain: chain) }
        }
        visit(application, chain: [])
        guard !matches.isEmpty else { return .otherElement }
        func related(_ chain: [FBSimulatorAXNode]) -> Bool {
            // The target is on the chain (the element is the target or inside it), or the element is on
            // the chain down to the target (it is around the target).
            if chain.contains(where: { $0.nativeIdentity == targetIdentity }) { return true }
            guard let element = chain.last else { return false }
            if contains(element, targetIdentity) { return true }
            // The target's own title, listed beside it: text wholly inside the target that says what the
            // target's label says. A picture, or other text, may be a control of its own.
            guard let frame = element.frame, let whole = target.frame, whole.insetBy(dx: -0.5, dy: -0.5).contains(frame),
                  element.children.isEmpty, element.type == "StaticText",
                  let text = element.label, !text.isEmpty, let label = target.label else { return false }
            return label == text || label.contains(text)
        }
        return matches.allSatisfy(related) ? .clear : .otherElement
    }

    private static func contains(_ node: FBSimulatorAXNode, _ identity: FBSimulatorAXNativeIdentity) -> Bool {
        node.nativeIdentity == identity || node.children.contains { contains($0, identity) }
    }

    private static func same(_ first: CGSize, _ second: CGSize) -> Bool {
        abs(first.width - second.width) < 1 && abs(first.height - second.height) < 1
    }
}

/// What a device's live lookup found at a point.
struct PhysicalAgentHit: Codable, Sendable, Equatable {
    let pid: Int32
    let identifier: String?
    /// As the device reports it: from the app's own pane or window, not the display's corner.
    let frame: CGRect
    /// Present when the lookup also asked the element about itself.
    var focused: Bool? = nil
    var value: String? = nil
    var role: String? = nil
    var label: String? = nil
    /// The range a slider reports for its value, where it reports one.
    var minimum: Double? = nil
    var maximum: Double? = nil

    /// What a lookup also asks the element it finds.
    enum Detail: String, Codable, Sendable {
        case none
        /// Whether it has the keyboard's focus, with its value, label and role.
        case focus
        /// Its value and the range it reports.
        case value
        /// Its label and role.
        case label
    }
}
