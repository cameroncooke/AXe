import AXeCore
import Foundation
import FBSimulatorControl

/// The selected broker and HID session own this action. Each read has its own
/// native reservation; no tap operation is retained across the point reads.
@MainActor
final class AgentModePathAdmissionGuard: FBSimulatorHIDInputAdmissionGuard {
    private let simulator: FBSimulator
    private let feed: FBSimulatorHIDNativeFreshnessProvider
    private let admission: AgentModeAdmission
    private let nativeTarget: SelectedNativeTarget
    private enum Kind: String { case swipe, drag, pinch }
    private let kind: Kind
    private let starts: [CGPoint]
    private let ends: [CGPoint]
    private let centre: CGPoint?
    private let deadline: DispatchTime
    private(set) var failure: AgentModeFailure?

    init(simulator: FBSimulator, feed: FBSimulatorHIDNativeFreshnessProvider,
         admission: AgentModeAdmission, path: SelectedHIDPath) throws {
        guard path.kind == .swipe || path.kind == .drag, let startX = path.startX, let startY = path.startY,
              let endX = path.endX, let endY = path.endY, admission.target != nil else {
            throw AgentModeFailure("unsupportedTargetPath", "AXe could not check the whole path to this control, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        self.simulator = simulator
        self.feed = feed
        self.admission = admission
        nativeTarget = try Self.target(from: admission)
        kind = path.kind == .drag ? .drag : .swipe
        starts = [CGPoint(x: startX, y: startY)]
        ends = [CGPoint(x: endX, y: endY)]
        centre = nil
        deadline = DispatchTime.now() + 8
    }

    init(simulator: FBSimulator, feed: FBSimulatorHIDNativeFreshnessProvider,
         admission: AgentModeAdmission, pinch: SelectedHIDPinch) throws {
        try pinch.validate()
        guard admission.target != nil else {
            throw AgentModeFailure("unsupportedPinchReference", "A reference pinch requires an exact native area.")
        }
        // An agent pinch always carries the centre of its area and its radius.
        guard let centerX = pinch.centerX, let centerY = pinch.centerY, let radius = pinch.radius else {
            throw AgentModeFailure("unsupportedPinchReference", "A reference pinch requires its area centre and radius.")
        }
        self.simulator = simulator
        self.feed = feed
        self.admission = admission
        nativeTarget = try Self.target(from: admission)
        kind = .pinch
        centre = CGPoint(x: centerX, y: centerY)
        starts = [CGPoint(x: centerX - radius, y: centerY), CGPoint(x: centerX + radius, y: centerY)]
        let endRadius = radius * pinch.scale
        ends = [CGPoint(x: centerX - endRadius, y: centerY), CGPoint(x: centerX + endRadius, y: centerY)]
        deadline = DispatchTime.now() + 8
    }

    func validate(observation: FBSimulatorHIDSessionObservation, firstEvent: FBSimulatorHIDEvent) async throws {
        do {
            try checkDeadline()
            try admission.validateContext(observation)
            if kind == .drag || kind == .pinch {
                let bounds = CGRect(origin: .zero, size: observation.displayContext.logicalSize)
                guard (starts + ends).allSatisfy({ bounds.contains($0) }) else {
                    throw AgentModeFailure("invalid\(kind.rawValue.capitalized)Geometry", "The \(kind.rawValue) path is outside the current selected display.")
                }
            }
            try validateFirstEvent(firstEvent)
            var initialHits: [FBSimulatorAXNode?] = []
            for start in starts { initialHits.append(try await pointHit(at: start, observation: observation)) }
            let tree = try await PhaseTimer.measure("native.pathGuard.tree") {
                try await FBSimulatorAXSnapshot.acquire(for: simulator, expectedPID: admission.expectedPID,
                    observation: observation, freshnessProvider: feed, policy: try policy(attempts: 2),
                    includeNativeIdentity: nativeTarget.nativeIdentity != nil)
            }
            guard tree.outcome == .ready, let snapshot = tree.snapshot else {
                throw AgentModeFailure("\(kind.rawValue)TreeReadFailed", "AXe could not read the \(kind.rawValue) target before input, so nothing was sent. \(AgentModeFailure.actFromCapture)")
            }
            try checkDeadline()
            let currentTree = try AgentModeSnapshot(roots: snapshot.roots, nativeIdentityMetadata: snapshot.nativeIdentityMetadata,
                context: admission.context)
            try admission.validateScreen(currentTree)
            for (start, hit) in zip(starts, initialHits) {
                try validateRelationship(hit: hit, start: start, tree: currentTree, roots: snapshot.roots)
            }
            // Confirm every initial hit after the same fresh tree, before either DOWN.
            for (start, initialHit) in zip(starts, initialHits) {
                let confirmedHit = try await pointHit(at: start, observation: observation)
                let same: Bool
                switch (initialHit, confirmedHit) {
                case (nil, nil): same = true
                case let (initial?, confirmed?): same = sameSignature(initial, confirmed)
                default: same = false
                }
                guard same else {
                    throw AgentModeFailure("\(kind.rawValue)HitChanged", "A different control is now at the \(kind.rawValue) start, so nothing was sent. \(AgentModeFailure.actFromCapture)")
                }
            }
            try checkDeadline()
            try feed.validateCurrentRevision(expected: observation)
        } catch {
            let reported: AgentModeFailure
            if let known = error as? AgentModeFailure {
                reported = known
            } else if error is CancellationError {
                reported = AgentModeFailure("\(kind.rawValue)Cancelled", "The \(kind.rawValue) was cancelled before input, so nothing was sent. \(AgentModeFailure.actFromCapture)")
            } else {
                reported = AgentModeFailure("\(kind.rawValue)AdmissionFailed", "AXe's \(kind.rawValue) check failed before input, so nothing was sent. \(AgentModeFailure.actFromCapture)")
            }
            failure = reported
            throw reported
        }
    }

    private func validateFirstEvent(_ event: FBSimulatorHIDEvent) throws {
        switch kind {
        case .swipe, .drag:
            guard case let .touch(.down, x, y) = event, starts[0] == CGPoint(x: x, y: y) else {
                throw AgentModeFailure("\(kind.rawValue)StartChanged", "The \(kind.rawValue) start point changed before input, so nothing was sent. \(AgentModeFailure.actFromCapture)")
            }
        case .pinch:
            guard case let .twoFingerTouch(.down, first, second) = event,
                  first == starts[0], second == starts[1], first != second else {
                throw AgentModeFailure("pinchStartChanged", "The pinch start points changed before input, so nothing was sent. \(AgentModeFailure.actFromCapture)")
            }
        }
    }

    /// Nil only for a swipe start in empty space; the fresh tree must then account for the point.
    private func pointHit(at start: CGPoint, observation: FBSimulatorHIDSessionObservation) async throws -> FBSimulatorAXNode? {
        let result = try await PhaseTimer.measure("native.pathGuard.pointHit") {
            try await FBSimulatorAXSnapshot.acquire(at: start, for: simulator,
                expectedPID: admission.expectedPID, observation: observation, freshnessProvider: feed,
                policy: try policy(), includeNativeIdentity: nativeTarget.nativeIdentity != nil)
        }
        if kind == .swipe, result.outcome == .noElementAtPoint {
            try checkDeadline()
            return nil
        }
        let native = result.outcome == .ready && result.snapshot?.roots.first?.pid == admission.expectedPID
        if kind == .swipe, !native {
            // A web page in the app draws in its own WebKit process; the swipe scrolls the page.
            return try await webPageHit(at: start, observation: observation)
        }
        // A swipe's hit names what is under the finger, and the tree decides whether that is
        // inside the area. Its frame need not hold the point: a Home screen icon answers for the
        // gap beside it, 4 points outside its frame (iOS 27.3). A drag or pinch acts on the hit.
        guard result.outcome == .ready, let snapshot = result.snapshot, snapshot.roots.count == 1,
              let hit = snapshot.roots.first, hit.pid == admission.expectedPID,
              hit.type?.isEmpty == false, hit.hidden != true, hit.enabled != false,
              let frame = hit.frame, frame.isUsableAgentFrame, kind == .swipe || frame.contains(start) else {
            throw AgentModeFailure("\(kind.rawValue)PointReadFailed", "AXe could not confirm the control at the \(kind.rawValue) start, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        try checkDeadline()
        return hit
    }

    /// The element at a swipe start on a WebKit page: another process than the app's, proved to
    /// be a page process, with the app still in front.
    private func webPageHit(at start: CGPoint, observation: FBSimulatorHIDSessionObservation) async throws -> FBSimulatorAXNode {
        do {
            let hit = try await PhaseTimer.measure("native.pathGuard.webPointHit") {
                try await FBSimulatorAXSnapshot.webElement(at: start, for: simulator, expectedPID: admission.expectedPID,
                    observation: observation, freshnessProvider: feed, timeoutSeconds: 3, pageOnly: true)
            }
            try checkDeadline()
            return hit
        } catch let failure as AgentModeFailure {
            throw failure
        } catch {
            throw await unreadableStart(at: start, observation: observation)
        }
    }

    /// Why a swipe start gave neither the app's own element nor a web page: another process
    /// draws there (a Home screen widget, a keyboard), or the app did not answer for the point.
    private func unreadableStart(at start: CGPoint, observation: FBSimulatorHIDSessionObservation) async -> AgentModeFailure {
        let owner = try? await PhaseTimer.measure("native.pathGuard.startOwner") {
            try await FBSimulatorAXSnapshot.pointElements(at: [start], for: simulator, expectedPID: admission.expectedPID,
                observation: observation, freshnessProvider: feed, timeoutSeconds: 2).first?.pid
        }
        return AgentModePathIdentityPolicy.unreadableStart(ownerPID: owner, expectedPID: admission.expectedPID)
    }

    private func validateRelationship(hit: FBSimulatorAXNode?, start: CGPoint, tree: AgentModeSnapshot,
                                      roots: [FBSimulatorAXNode]) throws {
        guard let expected = admission.target else {
            throw AgentModeFailure("unsupportedIdentity", "This control has no unique ID or label for AXe to check, so nothing was sent. Choose a labelled control or scroll area from the capture in this reply, or use coordinates.")
        }
        let target: FBSimulatorAXNode
        if kind == .pinch, case let .semantic(selectorKind, value, _) = nativeTarget {
            target = try tree.pinchNode(kind: selectorKind, value: value, type: expected.type)
        } else {
            target = try tree.match(target: nativeTarget)
        }
        try expected.validate(target)
        guard target.pid == admission.expectedPID, target.hidden != true, target.enabled != false,
              let frame = target.frame, frame.isUsableAgentFrame, frame.contains(start),
              kind == .drag || ends.allSatisfy({ frame.contains($0) }) else {
            throw AgentModeFailure("\(kind.rawValue)TargetMismatch", "The \(kind.rawValue) path is outside the selected area now, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        if kind == .pinch, centre != CGPoint(x: frame.midX, y: frame.midY) {
            throw AgentModeFailure("pinchStartChanged", "The pinch area moved before input, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        if kind == .drag, start != CGPoint(x: frame.midX, y: frame.midY) {
            throw AgentModeFailure("dragStartChanged", "The drag target moved before input, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        guard let hit else {
            try validateEmptyStart(start, area: target, tree: tree)
            return
        }
        // A start on a web page (proved by webPageHit): the selected area holds the whole path.
        if kind == .swipe, hit.pid != admission.expectedPID { return }
        if kind == .swipe, nativeTarget.nativeIdentity != nil,
           try AgentModeCoarseScrollAdmission.validateIfAncestor(hit: hit, area: target,
                start: start, ends: ends, snapshot: tree,
                logicalSize: CGSize(width: admission.context.logicalWidth, height: admission.context.logicalHeight)) {
            return
        }
        let chain: [Int]
        do {
            chain = try AgentModePathIdentityPolicy.ancestorChain(hit: hit, area: target,
                roots: roots, snapshot: tree, usingNativeIdentity: nativeTarget.nativeIdentity != nil, gesture: kind.rawValue)
        } catch let failure as AgentModeFailure where kind == .swipe && failure.code == "pathIdentityChanged" {
            guard let container = AgentModePathIdentityPolicy.containerChain(hit: hit, start: start, roots: roots),
                  container.allSatisfy({ tree.nodes.indices.contains($0) }) else { throw failure }
            chain = container
        }
        guard let targetIndex = chain.firstIndex(where: { sameSignature(tree.nodes[$0], target) }) else {
            throw AgentModeFailure("\(kind.rawValue)TargetMismatch", "The \(kind.rawValue) start is outside the selected area now, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        if kind == .pinch, let hitIndex = chain.last {
            let element = tree.elements[hitIndex]
            guard element.state.visible, element.state.enabled else {
                throw AgentModeFailure("pinchTargetMismatch", "A pinch start point is on a hidden or disabled element, so nothing was sent. \(AgentModeFailure.actFromCapture)")
            }
        }
        let descendants = chain.dropFirst(targetIndex + 1)
        guard !descendants.contains(where: { index in
            let element = tree.elements[index]
            return element.role == .list || element.role == .scrollView ||
                (element.role == .other && element.actions.contains(.swipeWithin))
        }) else {
            throw AgentModeFailure("nestedScrollTarget", "The \(kind.rawValue) starts inside another scroll area. Select that scroll area.")
        }
    }

    /// A swipe may start where accessibility reports no element, as in the blank part of a scroll
    /// view. The fresh complete tree must account for the start: every element covering it is the
    /// selected area, one of its ancestors, or a passive descendant such as the area's content
    /// group (only the generic touch and long-press actions; no tap, typing or nested scrolling).
    /// A hittable gesture surface would have been the point read's hit, so it cannot pass here.
    private func validateEmptyStart(_ start: CGPoint, area: FBSimulatorAXNode, tree: AgentModeSnapshot) throws {
        guard kind == .swipe else {
            throw AgentModeFailure("\(kind.rawValue)PointReadFailed", "AXe could not confirm the control at the \(kind.rawValue) start, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        let areaIndex = try AgentModePathIdentityPolicy.uniqueIndex(matching: area, in: tree,
            usingNativeIdentity: nativeTarget.nativeIdentity != nil)
        let areaPath = tree.elements[areaIndex].path
        for (index, node) in tree.nodes.enumerated() where index != areaIndex {
            guard node.hidden != true, let frame = node.frame, frame.contains(start) else { continue }
            let element = tree.elements[index]
            if areaPath.hasPrefix(element.path + ".") { continue }
            let passive: Bool
            switch element.role {
            case .other, .image, .text: passive = element.actions.allSatisfy { $0 == .touch || $0 == .longPress }
            default: passive = false
            }
            guard element.path.hasPrefix(areaPath + "."), passive else {
                throw AgentModeFailure("swipeStartCovered", "Another element covers the swipe start, so nothing was sent. Close what covers it or swipe another area, using the capture in this reply or describe-ui --agent if it has none.")
            }
        }
    }

    private func sameSignature(_ left: FBSimulatorAXNode, _ right: FBSimulatorAXNode) -> Bool {
        AgentModePathIdentityPolicy.sameSignature(left, right,
            usingNativeIdentity: nativeTarget.nativeIdentity != nil)
    }

    private static func target(from admission: AgentModeAdmission) throws -> SelectedNativeTarget {
        let target: SelectedNativeTarget
        if let selected = admission.nativeTarget { target = selected }
        else if let kind = admission.selectorKind, let value = admission.selectorValue {
            target = .semantic(kind: kind, value: value, elementType: admission.target?.type)
        } else {
            throw AgentModeFailure("unsupportedIdentity", "AXe could not resolve this gesture target to one control, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        try target.validate()
        switch target {
        case let .semantic(kind, _, _):
            guard kind == .id || kind == .label else {
                throw AgentModeFailure("unsupportedIdentity", "This control has no unique ID or label for AXe to check, so nothing was sent. Choose a labelled control or scroll area from the capture in this reply, or use coordinates.")
            }
        case let .nativeObject(identity, _):
            guard identity.pid == admission.expectedPID else {
                throw AgentModeFailure("unsupportedIdentity", "That control belongs to another app, so nothing was sent. \(AgentModeFailure.actFromCapture)")
            }
        }
        return target
    }

    /// Point reads keep one attempt. The tree read uses two: a direct first read, with runtime
    /// preparation only after a verified empty tree, as ordinary descriptions do.
    private func policy(attempts: Int = 1) throws -> FBSimulatorAXAcquisitionPolicy {
        try Task.checkCancellation()
        let now = DispatchTime.now()
        guard now < deadline else {
            throw AgentModeFailure("\(kind.rawValue)AdmissionTimeout", "AXe's \(kind.rawValue) check timed out before input; the app may be busy, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        let remaining = Double(deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000_000
        return try FBSimulatorAXAcquisitionPolicy(timeoutSeconds: remaining, maximumAttempts: attempts)
    }

    private func checkDeadline() throws {
        try Task.checkCancellation()
        guard DispatchTime.now() < deadline else {
            throw AgentModeFailure("\(kind.rawValue)AdmissionTimeout", "AXe's \(kind.rawValue) check timed out before input; the app may be busy, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
    }
}

/// A point identity is evidence only when it occurs once in the current complete tree.
/// The semantic signature remains independent of optional native-object metadata.
enum AgentModePathIdentityPolicy {
    static func ancestorChain(hit: FBSimulatorAXNode, area: FBSimulatorAXNode,
                              roots: [FBSimulatorAXNode], snapshot: AgentModeSnapshot,
                              usingNativeIdentity: Bool, gesture: String = "swipe") throws -> [Int] {
        if usingNativeIdentity {
            // Count every occurrence before type, focus or visibility can hide a copy.
            _ = try uniqueIndex(matching: hit, in: snapshot, usingNativeIdentity: true)
            _ = try uniqueIndex(matching: area, in: snapshot, usingNativeIdentity: true)
        }
        var count = 0
        var offset = 0
        var matched: [Int]?
        func walk(_ node: FBSimulatorAXNode, parents: [Int]) {
            guard count < 2 else { return }
            let index = offset
            offset += 1
            let chain = parents + [index]
            if sameSignature(node, hit, usingNativeIdentity: usingNativeIdentity) {
                count += 1
                if count == 1 { matched = chain }
            }
            for child in node.children { walk(child, parents: chain) }
        }
        for root in roots { walk(root, parents: []) }
        guard count == 1, let chain = matched,
              chain.allSatisfy({ snapshot.nodes.indices.contains($0) }),
              chain.contains(where: { sameSignature(snapshot.nodes[$0], area,
                  usingNativeIdentity: usingNativeIdentity) }) else {
            // The hit can also be a view accessibility does not list, such as the Home screen's
            // background (#87), so this does not claim the screen moved.
            throw AgentModeFailure("pathIdentityChanged", "AXe could not confirm that the \(gesture)'s start point is inside the area you chose, so nothing was sent. Act again with the area's ref from a current capture. Use coordinates only if a fresh screenshot shows the start point is on that area, and pass the capture's snapshot ID.")
        }
        return chain
    }

    /// A hit the tree does not list as it is, found by its children. Between Home screen icons
    /// the point read answers with the page's icon container as an unnamed full-screen Group,
    /// where the tree has that page as a Button of no size (iOS 27.3). The hit stands for the
    /// one node in the tree that has the same children in the same order, at least one of them
    /// named; its chain then goes through the same checks as a listed hit's.
    static func containerChain(hit: FBSimulatorAXNode, start: CGPoint, roots: [FBSimulatorAXNode]) -> [Int]? {
        func named(_ node: FBSimulatorAXNode) -> Bool {
            node.identifier?.isEmpty == false || node.label?.isEmpty == false
        }
        guard !named(hit), hit.frame?.contains(start) == true, hit.children.contains(where: named) else { return nil }
        var offset = 0
        var matches: [[Int]] = []
        func walk(_ node: FBSimulatorAXNode, parents: [Int]) {
            let chain = parents + [offset]
            offset += 1
            if node.pid == hit.pid, node.children.count == hit.children.count,
               zip(node.children, hit.children).allSatisfy({ sameSignature($0, $1, usingNativeIdentity: false) }) {
                matches.append(chain)
            }
            for child in node.children { walk(child, parents: chain) }
        }
        for root in roots { walk(root, parents: []) }
        return matches.count == 1 ? matches[0] : nil
    }

    static func unreadableStart(ownerPID: Int32?, expectedPID: Int32) -> AgentModeFailure {
        if let ownerPID, ownerPID > 0, ownerPID != expectedPID {
            return AgentModeFailure("swipeStartForeign", "Another process draws the content at the swipe start (a widget or a keyboard, for example), and AXe cannot check a start there, so nothing was sent. Swipe an area that starts on the app's own content, or use coordinates with this capture's snapshot ID if a fresh screenshot shows the start is where you want it.")
        }
        return AgentModeFailure("swipePointNotReady", "The app did not answer for the swipe start, so nothing was sent. The screen may still be settling: run describe-ui --agent and act again from that capture.")
    }

    static func uniqueIndex(matching node: FBSimulatorAXNode, in snapshot: AgentModeSnapshot,
                            usingNativeIdentity: Bool) throws -> Int {
        let candidates: [Int]
        if usingNativeIdentity {
            guard snapshot.nativeIdentityMetadata?.complete == true, let identity = node.nativeIdentity,
                  identity.pid > 0, identity.objectID > 0, identity.pid == node.pid else {
                throw AgentModeFailure("incompleteNativeIdentity", "The reference path requires complete current native identity evidence.")
            }
            candidates = snapshot.nodes.indices.filter { snapshot.nodes[$0].nativeIdentity == identity }
        } else {
            candidates = snapshot.nodes.indices.filter {
                sameSignature(snapshot.nodes[$0], node, usingNativeIdentity: false)
            }
        }
        guard candidates.count == 1, let index = candidates.first,
              sameSignature(snapshot.nodes[index], node, usingNativeIdentity: usingNativeIdentity) else {
            throw AgentModeFailure("pathIdentityChanged", "The control for this gesture is gone, duplicated or changed, so nothing was sent. \(AgentModeFailure.actFromCapture)")
        }
        return index
    }

    static func sameSignature(_ left: FBSimulatorAXNode, _ right: FBSimulatorAXNode,
                              usingNativeIdentity: Bool) -> Bool {
        let semantic = left.pid == right.pid && left.type == right.type &&
            left.identifier == right.identifier && left.label == right.label &&
            left.value == right.value && left.frame == right.frame
        guard usingNativeIdentity else { return semantic }
        return semantic && left.nativeIdentity != nil && left.nativeIdentity == right.nativeIdentity &&
            left.role == right.role && left.subrole == right.subrole && left.roleDescription == right.roleDescription &&
            left.focused == right.focused && left.enabled == right.enabled && left.hidden == right.hidden
    }
}
