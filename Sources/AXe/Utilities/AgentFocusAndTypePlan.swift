import Foundation
import FBSimulatorControl

/// One explicit focus transition. Public reference-batch layouts remain immutable.
/// Path ordinals do not identify a field when the keyboard changes sibling order.
struct AgentFocusAndTypePlan: Sendable {
    let fieldTarget: SelectedNativeTarget
    private let expectedPID: Int32
    private let context: SelectedHIDContext
    private var original: FBSimulatorAXNode
    private var observedIdentity: FBSimulatorAXNativeIdentity?

    init(snapshot: AgentModeSnapshot, ref: String, context: SelectedHIDContext, pid: Int32) throws {
        let node = try snapshot.node(ref: ref, requiredAction: .tap)
        let target = try snapshot.target(ref: ref)
        try SelectedKeyboardFocusPolicy.validateIdentity(node, expectedPID: pid, fieldTarget: target)
        self.fieldTarget = target
        self.expectedPID = pid
        self.context = context
        self.original = node
        self.observedIdentity = node.nativeIdentity
        _ = try resolve(snapshot: snapshot, context: context, pid: pid, requiringFocus: false)
    }

    func validateBeforeTap(snapshot: AgentModeSnapshot, context: SelectedHIDContext, pid: Int32) throws {
        _ = try resolve(snapshot: snapshot, context: context, pid: pid, requiringFocus: false)
    }

    /// This read establishes the new baseline. The later ordinary type path still
    /// compares its exact value/frame before the first key and checks every DOWN.
    func focusedBaseline(snapshot: AgentModeSnapshot, context: SelectedHIDContext,
                         pid: Int32) throws -> AgentFocusAndTypePlan {
        let resolved = try resolve(snapshot: snapshot, context: context, pid: pid, requiringFocus: true,
            allowingFocusValueChange: true)
        var baseline = self
        baseline.original = resolved.node
        baseline.observedIdentity = observedIdentity ?? resolved.node.nativeIdentity
        return baseline
    }

    func focusedReference(snapshot: AgentModeSnapshot, context: SelectedHIDContext, pid: Int32) throws -> String {
        try resolve(snapshot: snapshot, context: context, pid: pid, requiringFocus: true).ref
    }

    /// The baseline on the field an app put in place of the tapped one, or nil when there is none.
    /// Tapping Safari's address field (a TextField "Address") removes it and shows an unnamed focused
    /// TextArea holding the URL (iPhone 16, iOS 27.3). The plan moves only when the tapped field is
    /// gone, the app had no focused text field before the tap, and it has exactly one now, which
    /// offers typing. `before` is the table the plan was made from.
    func replacementBaseline(before: AgentModeSnapshot, after: AgentModeSnapshot,
                             context: SelectedHIDContext, pid: Int32) -> AgentFocusAndTypePlan? {
        guard self.context == context, pid == expectedPID, after.hasNativeOwner(expectedPID),
              Self.focusedFields(in: before, pid: expectedPID).isEmpty else { return nil }
        do {
            _ = try after.reference(target: fieldTarget)
            return nil
        } catch let refusal as AgentModeFailure where refusal.code == "targetMissing" {
        } catch { return nil }
        let focused = Self.focusedFields(in: after, pid: expectedPID)
        guard focused.count == 1, let ref = focused.first,
              let plan = try? AgentFocusAndTypePlan(snapshot: after, ref: ref, context: context, pid: pid)
        else { return nil }
        return try? plan.focusedBaseline(snapshot: after, context: context, pid: pid)
    }

    /// Every focused text input of the app, typeable or not: a second one of any kind is ambiguity.
    private static func focusedFields(in snapshot: AgentModeSnapshot, pid: Int32) -> [String] {
        snapshot.elements.indices.compactMap { index in
            let node = snapshot.nodes[index], element = snapshot.elements[index]
            return element.role == .textField && node.focused == true && node.pid == pid ? element.ref : nil
        }
    }

    private func resolve(snapshot: AgentModeSnapshot, context: SelectedHIDContext, pid: Int32,
                         requiringFocus: Bool, allowingFocusValueChange: Bool = false) throws -> (node: FBSimulatorAXNode, ref: String) {
        _ = try AgentModePIDPolicy.verifiedPID(pid, expected: expectedPID)
        guard self.context == context, snapshot.hasNativeOwner(expectedPID) else {
            throw AgentModeFailure("focusContextChanged", "The app or display changed while AXe was focusing the field, so nothing was typed; the focus tap may have been sent (see the action receipt). Act again from the capture in this reply.")
        }
        let ref = try snapshot.reference(target: fieldTarget)
        let node: FBSimulatorAXNode
        do {
            node = try snapshot.node(ref: ref, requiredAction: requiringFocus ? .typeText : .tap)
        } catch let refusal as AgentModeFailure where requiringFocus && refusal.code == "unsupportedReference"
            && (try? snapshot.node(ref: ref, requiredAction: .tap)) != nil {
            // The field is still there and tappable, and is not the focused field. The tap was sent,
            // so the reply must not say that nothing was: in Reminders, a note that has text takes
            // focus only where the text is, and a tap at the centre of its frame leaves focus alone.
            throw AgentModeFailure.fieldNotFocused
        }
        guard try snapshot.target(ref: ref) == fieldTarget else {
            throw AgentModeFailure("focusTargetChanged", "The field changed while AXe was focusing it, so nothing was typed; the focus tap may have been sent (see the action receipt). Check the field in the capture in this reply, then type again.")
        }
        try SelectedKeyboardFocusPolicy.validateIdentity(node, expectedPID: expectedPID, fieldTarget: fieldTarget)
        guard node.type == original.type, node.identifier == original.identifier, node.label == original.label,
              node.role == original.role, node.subrole == original.subrole,
              node.roleDescription == original.roleDescription, node.customActionNames == original.customActionNames,
              allowingFocusValueChange || node.value == original.value,
              node.pid == original.pid, node.enabled == true, node.hidden == false, node.focused != nil else {
            throw AgentModeFailure("focusTargetChanged", "The field changed while AXe was focusing it, so nothing was typed; the focus tap may have been sent (see the action receipt). Check the field in the capture in this reply, then type again.")
        }
        if let observedIdentity {
            try observedIdentity.validate()
            guard observedIdentity.pid == expectedPID, node.nativeIdentity == observedIdentity else {
                throw AgentModeFailure("focusTargetChanged", "The field changed while AXe was focusing it, so nothing was typed; the focus tap may have been sent (see the action receipt). Check the field in the capture in this reply, then type again.")
            }
        }
        // Retain object evidence when available, without granting anonymous or alias authority.
        if let identity = node.nativeIdentity {
            try identity.validate()
            guard identity.pid == expectedPID,
                  snapshot.nodes.filter({ $0.nativeIdentity == identity }).count == 1 else {
                throw AgentModeFailure("focusTargetChanged", "AXe found the field more than once on screen, so nothing was typed; the focus tap may have been sent (see the action receipt). Type into its ref from the capture in this reply.")
            }
        }
        guard let frame = node.frame,
              frame.isUsableAgentFrame,
              CGRect(x: 0, y: 0, width: context.logicalWidth, height: context.logicalHeight).contains(frame) else {
            throw AgentModeFailure("focusTargetChanged", "The field is off screen or has no size, so nothing was typed. Scroll it into view, then act again from the capture in this reply.")
        }
        if requiringFocus {
            try SelectedKeyboardFocusPolicy.validate(node, expectedPID: expectedPID, fieldTarget: fieldTarget)
        }
        return (node, ref)
    }
}

/// The existing batch output represents two input phases, including partial failure.
struct AgentFocusAndTypeProgress {
    private(set) var steps: [AgentBatchStepReceipt] = []
    private(set) var completed = 0
    var pendingIndex: Int { steps.count + 1 }

    mutating func append(_ response: SelectedHIDResponse, action: AgentBatchStep.Action) throws {
        guard steps.count < 2, let result = response.agent else {
            throw AgentModeFailure("missingFocusTypeResult", "A focus/type phase returned no usable result. Inspect input before more actions.")
        }
        let receipt = result.data.action
        let didComplete = receipt?.outcome == "enqueuedAndDrained" && receipt?.cleanup != "uncertain"
            && receipt?.quarantine == nil
        if didComplete { completed += 1 }
        steps.append(AgentBatchStepReceipt(index: pendingIndex, action: action,
            status: didComplete ? "completed" : "failed", requestID: response.requestID,
            receipt: receipt, error: result.error, cache: result.data.cache, context: result.data.context))
        if let error = result.error { throw error }
        guard didComplete else {
            throw AgentModeFailure("focusTypeInputFailed", "The focus/type phase did not finish. Later input was stopped; no input was replayed.")
        }
    }

    mutating func reject(_ error: AgentModeFailure, context: SelectedHIDContext?) {
        guard steps.count < 2, steps.last?.status != "failed" else { return }
        steps.append(AgentBatchStepReceipt(index: pendingIndex, action: steps.isEmpty ? .tap : .type,
            status: "rejectedBeforeInput", requestID: UUID(), receipt: nil, error: error,
            cache: AgentModeCacheState(status: "invalidated", reason: error.code, requiresRefresh: true), context: context))
    }

    func receipt(stopped: Bool) -> AgentBatchReceipt {
        AgentBatchReceipt(totalSteps: 2, completedSteps: completed, steps: steps,
            stoppedAt: stopped ? min(2, max(1, steps.count)) : nil)
    }

    /// Both phases as one batch step. It completes only when the focus tap and the typing both
    /// completed. Events from either phase are input: a delivered focus tap followed by refused or
    /// failed typing is `failedNoReplay` (or typing's own failure), never stopped before input.
    static func stepAction(_ phases: AgentBatchReceipt?, failed: Bool, cleanup: String,
                           quarantine: SelectedHIDQuarantine?, retried: Bool) -> AgentModeActionReceipt {
        let steps = phases?.steps ?? []
        let events = steps.reduce(0) { $0 + ($1.receipt?.enqueuedEventCount ?? 0) }
        let typing = steps.count == 2 ? steps[1].receipt : nil
        let outcome: String
        if !failed && phases?.completedSteps == 2 {
            outcome = "enqueuedAndDrained"
        } else if events == 0 {
            outcome = "failedBeforeInput"
        } else if let typing, typing.outcome != "enqueuedAndDrained" {
            outcome = typing.outcome
        } else {
            outcome = "failedNoReplay"
        }
        let last = steps.last(where: { $0.receipt != nil })?.receipt
        return AgentModeActionReceipt(kind: .focusAndType, outcome: outcome, enqueuedEventCount: events,
            cleanup: last?.cleanup ?? cleanup, replayed: false, quarantine: last?.quarantine ?? quarantine,
            slider: nil, sliderValue: nil,
            retried: retried || steps.contains { $0.receipt?.retried == true } ? true : nil)
    }
}
