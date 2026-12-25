import MirrorCore
import MirrorProtocol
import MirrorSession
import MirrorUI
import SwiftUI

extension View {
    /// Asks before the Mac's simulator service is restarted, wherever that is offered: it shuts
    /// down every simulator on the Mac, and someone else, or an agent, may be using one.
    public func confirmsServiceRestart(_ session: StreamSession) -> some View {
        alert("Restart your Mac’s simulator service?", isPresented: Binding(
            get: { session.confirmingServiceRestart != nil },
            set: { if !$0 { session.confirmingServiceRestart = nil } }
        ), presenting: session.confirmingServiceRestart) { simulator in
            Button("Restart Service", role: .destructive) { session.restartService(for: simulator) }
            Button("Cancel", role: .cancel) {}
        } message: { simulator in
            Text("Every simulator running on your Mac shuts down, including any that Xcode or an agent is using. Nothing saved in them is lost. “\(simulator.name)” is started again afterwards.")
        }
    }
}
