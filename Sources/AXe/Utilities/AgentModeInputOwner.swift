import Foundation

/// What agent mode needs from the thing that reads a screen and sends input to it. A simulator's is
/// `SelectedHIDOwner`; a physical device's is `PhysicalAgentOwner`. The controller plans every action
/// as one native request and judges its reply, so both give the same refs, checks and results.
@MainActor
protocol AgentModeInputOwner: AnyObject {
    var brokerID: UUID { get }
    var isBusy: Bool { get }
    var currentTime: TimeInterval { get }
    func perform(_ request: SelectedHIDRequest, batchTap: (any AgentOwnedTapAdmission)?) async -> SelectedHIDResponse
    func maintain(retainingAgentSnapshot: Bool) async
    func rejectBusy(_ request: SelectedHIDRequest) -> SelectedHIDResponse
}

extension AgentModeInputOwner {
    func perform(_ request: SelectedHIDRequest) async -> SelectedHIDResponse {
        await perform(request, batchTap: nil)
    }
}

extension SelectedHIDOwner: AgentModeInputOwner {
    func maintain() async { await maintain(retainingAgentSnapshot: false) }
}
