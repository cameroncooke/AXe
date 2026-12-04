import Foundation

enum AccessibilityQuery {
    case id(String)
    case label(String)
    case value(String)

    /// Whether the selector names this element: its trimmed ID, label or value, and the exact type when
    /// one is given. The same test on a simulator and on a device.
    func matches(_ element: AccessibilityElement, elementType: String? = nil) -> Bool {
        guard elementType == nil || element.type == elementType else { return false }
        switch self {
        case .id(let value): return element.normalizedUniqueId == value.trimmingCharacters(in: .whitespacesAndNewlines)
        case .label(let value): return element.normalizedLabel == value.trimmingCharacters(in: .whitespacesAndNewlines)
        case .value(let value): return element.normalizedValue == value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    var allowsSiblingRedirection: Bool {
        switch self {
        case .label:
            return true
        case .id, .value:
            return false
        }
    }
}

enum ElementResolutionError: LocalizedError, UserFacingError {
    case notFound(kind: String, value: String)
    case multipleMatches(count: Int, kind: String, value: String, hasUniqueIDs: Bool)
    case invalidFrame(reason: String)
    case multipleSwitchDescendants(count: Int, selectorDescription: String)
    /// Another element, named, or nothing accessible is at the tap point.
    case covered(by: String?)

    var errorDescription: String? {
        let tip = AccessibilityTargetResolver.describeUITip
        switch self {
        case .notFound(let kind, let value):
            return "No accessibility element matched \(kind) '\(value)'. \(tip)"
        case .multipleMatches(let count, let kind, let value, let hasUniqueIDs):
            if hasUniqueIDs {
                return "Multiple (\(count)) accessibility elements matched \(kind) '\(value)'. Use --id when labels are not unique. \(tip)"
            }
            return "Multiple (\(count)) accessibility elements matched \(kind) '\(value)', and none of the matches expose AXUniqueId on this screen. Use coordinates for this step (tap -x/-y) or target a more specific screen/state. \(tip)"
        case .invalidFrame(let reason):
            return "\(reason) \(tip)"
        case .multipleSwitchDescendants(let count, let selectorDescription):
            return "Matched element for \(selectorDescription) contains multiple (\(count)) switch/toggle controls. Target the switch more specifically with --id when available, or use coordinates. Use --element-type only when describe-ui reports a specific target type like Switch or Toggle. \(tip)"
        case .covered(let cover):
            let what = cover.map { "Another element, \($0), is" } ?? "Nothing accessible is"
            return "\(what) at the matched element's tap point, so no input was sent. Scroll the element into view or close what covers it, then tap again."
        }
    }

    var isNotFound: Bool {
        if case .notFound = self { return true }
        return false
    }

    var userFacingDescription: String {
        errorDescription ?? "AXe could not resolve the requested accessibility element."
    }
}

struct AccessibilityMatch {
    let element: AccessibilityElement
    let selectorDescription: String
    let applicationFrame: AccessibilityElement.Frame?
    var applicationPID: Int32? = nil
}

struct AccessibilityTargetResolver {
    static let describeUITip = "Make sure the app is on the expected screen, then run `axe describe-ui --udid <SIMULATOR_UDID>` and prefer --id when available."

    private static let wideSwitchActivationWidthThreshold = 100.0
    private static let switchTrailingActivationInset = 31.0

    static func resolveElement(
        roots: [AccessibilityElement],
        query: AccessibilityQuery,
        elementType: String? = nil
    ) throws -> AccessibilityMatch {
        let matches = roots.flatMap { $0.flattened() }.filter { query.matches($0, elementType: elementType) }
        let matchedElement: AccessibilityElement
        let selectorDescription: String

        switch query {
        case .id(let rawValue):
            matchedElement = try selectUniqueMatch(matches, kind: "--id", value: rawValue)
            selectorDescription = "--id '\(rawValue)'"
        case .label(let rawValue):
            matchedElement = try selectBestLabelMatch(matches, value: rawValue)
            selectorDescription = "--label '\(rawValue)'"
        case .value(let rawValue):
            matchedElement = try selectBestLabelMatch(matches, kind: "--value", value: rawValue)
            selectorDescription = "--value '\(rawValue)'"
        }

        // In split view the tree holds two applications; the match belongs to one of them.
        // The owner is the application of the match's process; two apps can use the same identifier, so
        // looking the element up in each tree is only for a match that names no process.
        let owners: [AccessibilityElement]
        if roots.count < 2 {
            owners = roots
        } else if let pid = matchedElement.pid, roots.filter({ $0.pid == pid }).count == 1 {
            owners = roots.filter { $0.pid == pid }
        } else {
            owners = roots.filter { contains(matchedElement, in: $0) }
        }
        return AccessibilityMatch(
            element: matchedElement,
            selectorDescription: selectorDescription,
            applicationFrame: applicationFrame(from: owners.isEmpty ? roots : owners),
            applicationPID: applicationPID(from: owners)
        )
    }

    static func resolveTap(
        roots: [AccessibilityElement],
        query: AccessibilityQuery,
        elementType: String? = nil
    ) throws -> TapResolution {
        let match = try resolveElement(roots: roots, query: query, elementType: elementType)

        let activationElement = try selectActivationElement(
            from: match.element,
            roots: roots,
            selectorDescription: match.selectorDescription,
            allowSiblingRedirection: query.allowsSiblingRedirection
        )

        guard let frame = activationElement.frame else {
            throw ElementResolutionError.invalidFrame(reason: "Matched element has no frame.")
        }
        guard frame.width > 0, frame.height > 0 else {
            throw ElementResolutionError.invalidFrame(reason: "Matched element has an invalid frame size (\(frame.width)x\(frame.height)).")
        }

        return TapResolution(
            point: activationPoint(for: activationElement, frame: frame),
            isSwitchLikeControl: activationElement.isSwitchLikeControl,
            element: activationElement
        )
    }

    /// Whether a lookup at a point found `wanted` itself, something that holds it, or one of its own
    /// parts: a row's centre is usually its label, and a tool button's its icon. Anything else is in the
    /// way, as a navigation bar is over content scrolled under it, and a lookup that found nothing means
    /// another view hides the point. A simulator's selector tap and scroll-until both judge by this, so
    /// an element scroll-until stops at is one the next tap reaches.
    static func owns(_ wanted: AccessibilityElement, hit: [AccessibilityElement]) -> Bool {
        hit.contains { found in
            holds(wanted, in: [found]) || holds(found, in: wanted.children ?? [])
        }
    }

    /// Whether `wanted` is one of the elements or inside one of them.
    private static func holds(_ wanted: AccessibilityElement, in elements: [AccessibilityElement]) -> Bool {
        elements.contains { samePlace($0, wanted) || holds(wanted, in: $0.children ?? []) }
    }

    /// The same element in two reads: the same identifier, or without one the same label in the same
    /// place. The type is not compared: a lookup at a point can name it differently from the tree (a
    /// list row is a Group in the tree and a Button at its point). An identifier is enough on its own,
    /// because a selector refuses one that two elements share, and a row still settling after a scroll
    /// is a few points lower in the second read.
    private static func samePlace(_ a: AccessibilityElement, _ b: AccessibilityElement) -> Bool {
        if let id = a.normalizedUniqueId, !id.isEmpty, id == b.normalizedUniqueId { return true }
        guard a.normalizedUniqueId == b.normalizedUniqueId, a.normalizedLabel == b.normalizedLabel else { return false }
        guard let first = a.frame, let second = b.frame else { return a.frame == nil && b.frame == nil }
        return abs(first.x - second.x) < 1 && abs(first.y - second.y) < 1
            && abs(first.width - second.width) < 1 && abs(first.height - second.height) < 1
    }

    /// An element as a message names it: its type, then its identifier, label or value.
    static func describe(_ element: AccessibilityElement) -> String {
        let name = element.normalizedUniqueId ?? element.normalizedLabel ?? element.normalizedValue
        return [element.type ?? "element", name.map { "'\($0)'" }].compactMap { $0 }.joined(separator: " ")
    }

    private static func activationPoint(
        for element: AccessibilityElement,
        frame: AccessibilityElement.Frame
    ) -> (x: Double, y: Double) {
        let centerY = frame.y + (frame.height / 2.0)

        if element.isSwitchLikeControl, frame.width > wideSwitchActivationWidthThreshold {
            return (x: frame.x + frame.width - switchTrailingActivationInset, y: centerY)
        }

        return (x: frame.x + (frame.width / 2.0), y: centerY)
    }

    private static func applicationPID(from roots: [AccessibilityElement]) -> Int32? {
        guard roots.count == 1, let application = roots.first, application.type == "Application",
              let pid = application.pid, pid > 0 else { return nil }
        return pid
    }

    private static func contains(_ element: AccessibilityElement, in root: AccessibilityElement) -> Bool {
        sameElement(root, element) || (root.children ?? []).contains { contains(element, in: $0) }
    }

    private static func applicationFrame(from roots: [AccessibilityElement]) -> AccessibilityElement.Frame? {
        roots.first { $0.type == "Application" }?.frame ?? roots.first?.frame
    }

    private static func selectUniqueMatch(
        _ matches: [AccessibilityElement],
        kind: String,
        value: String
    ) throws -> AccessibilityElement {
        guard !matches.isEmpty else {
            throw ElementResolutionError.notFound(kind: kind, value: value)
        }
        guard matches.count == 1 else {
            let hasUniqueIDs = matches.contains {
                guard let id = $0.normalizedUniqueId else { return false }
                return !id.isEmpty
            }
            throw ElementResolutionError.multipleMatches(count: matches.count, kind: kind, value: value, hasUniqueIDs: hasUniqueIDs)
        }
        return matches[0]
    }

    private static func selectBestLabelMatch(
        _ matches: [AccessibilityElement],
        kind: String = "--label",
        value: String
    ) throws -> AccessibilityElement {
        let switchLikeMatches = matches.filter(\.isSwitchLikeControl)
        if switchLikeMatches.count == 1 {
            return switchLikeMatches[0]
        }
        if switchLikeMatches.count > 1 {
            return try selectUniqueMatch(switchLikeMatches, kind: kind, value: value)
        }

        let actionableMatches = matches.filter(\.isActionable)
        if actionableMatches.count == 1 {
            return actionableMatches[0]
        }

        if actionableMatches.count > 1 {
            return try selectUniqueMatch(actionableMatches, kind: kind, value: value)
        }

        return try selectUniqueMatch(matches, kind: kind, value: value)
    }

    private static func selectActivationElement(
        from matchedElement: AccessibilityElement,
        roots: [AccessibilityElement],
        selectorDescription: String,
        allowSiblingRedirection: Bool
    ) throws -> AccessibilityElement {
        if matchedElement.isSwitchLikeControl {
            return matchedElement
        }

        let switchDescendants = matchedElement.switchLikeDescendantsIncludingSelf()
        if !switchDescendants.isEmpty {
            guard switchDescendants.count == 1 else {
                throw ElementResolutionError.multipleSwitchDescendants(
                    count: switchDescendants.count,
                    selectorDescription: selectorDescription
                )
            }
            return switchDescendants[0]
        }

        if matchedElement.isActionable {
            return matchedElement
        }

        if allowSiblingRedirection, let ancestor = nearestAncestor(of: matchedElement, in: roots) {
            let siblingSwitches = directSwitchLikeChildren(of: ancestor)
            if siblingSwitches.count == 1 {
                return siblingSwitches[0]
            }
        }

        return matchedElement
    }

    private static func directSwitchLikeChildren(of element: AccessibilityElement) -> [AccessibilityElement] {
        element.children?.filter(\.isSwitchLikeControl) ?? []
    }

    private static func nearestAncestor(
        of matchedElement: AccessibilityElement,
        in roots: [AccessibilityElement]
    ) -> AccessibilityElement? {
        for root in roots {
            if let ancestor = nearestAncestor(of: matchedElement, in: root, parent: nil) {
                return ancestor
            }
        }
        return nil
    }

    private static func nearestAncestor(
        of matchedElement: AccessibilityElement,
        in currentElement: AccessibilityElement,
        parent: AccessibilityElement?
    ) -> AccessibilityElement? {
        if sameElement(currentElement, matchedElement) {
            return parent
        }

        for child in currentElement.children ?? [] {
            if let ancestor = nearestAncestor(of: matchedElement, in: child, parent: currentElement) {
                return ancestor
            }
        }
        return nil
    }

    private static func sameElement(_ lhs: AccessibilityElement, _ rhs: AccessibilityElement) -> Bool {
        if let lhsID = lhs.normalizedStableUniqueId, let rhsID = rhs.normalizedStableUniqueId {
            return lhsID == rhsID
        }

        guard lhs.type == rhs.type,
              lhs.normalizedLabel == rhs.normalizedLabel,
              lhs.normalizedValue == rhs.normalizedValue,
              sameFrame(lhs.frame, rhs.frame) else {
            return false
        }

        if lhs.normalizedLabel == nil && lhs.normalizedValue == nil {
            return lhs.role == rhs.role
                && lhs.roleDescription == rhs.roleDescription
                && lhs.subrole == rhs.subrole
        }

        return true
    }

    private static func sameFrame(_ lhs: AccessibilityElement.Frame?, _ rhs: AccessibilityElement.Frame?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs.x == rhs.x
            && lhs.y == rhs.y
            && lhs.width == rhs.width
            && lhs.height == rhs.height
    }
}
