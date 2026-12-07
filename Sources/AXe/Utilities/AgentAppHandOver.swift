import FBSimulatorControl
import Foundation

/// When the screen an action left behind belongs to an app that has not answered yet. For about
/// 0.5 to 1 s after a tap that brings an app forward (an app icon, or the button of a system alert
/// shown over an app), iOS still reports SpringBoard as the frontmost application (iPhone 17,
/// iOS 27.3; once 2 s). A read in that time is SpringBoard's own tree with nothing to press but the
/// app's full-screen card, or it fails because the frontmost application changed while it ran. The
/// replacement capture is then read again, for whichever app is in front, until the app answers or
/// the limit passes. A fresh capture carries its own refs, so no ref is carried over to another app.
enum AgentAppHandOver {
    static let interval: Duration = .milliseconds(100)
    /// When the last read may start. A read that straddles the hand-over can itself take 1 to 2 s.
    static let timeLimit = 3.0
    /// Every element type SpringBoard has outside the card while only an app's card is on screen. A
    /// sheet, a button or a slider there (an alert, the Home screen, Control Centre) means
    /// SpringBoard is in use. Inside the card is the app's own chrome, which SpringBoard hosts: the
    /// status bar's "Return to Settings" button is there.
    static let passiveTypes: Set<String> = ["Application", "Group", "ScrollArea", "StaticText", "GenericElement", "Image"]
    static let cardPrefix = "card:"
    /// Sent with the capture when the limit passed and SpringBoard was still answering.
    static let notAnsweredStep = "The app that is opening has not shown its screen yet. Run describe-ui --agent before acting."

    /// SpringBoard answering for an app that fills the screen: one card, as large as the
    /// application, and nothing to press outside it. The App Switcher's cards are smaller than the screen.
    static func isAwaitingApp(_ roots: [FBSimulatorAXNode]) -> Bool {
        guard roots.count == 1, let root = roots.first, root.type == "Application",
              let screen = root.frame, !screen.isEmpty else { return false }
        var cards: [CGRect?] = []
        func passive(_ node: FBSimulatorAXNode) -> Bool {
            if node.identifier?.hasPrefix(cardPrefix) == true { cards.append(node.frame); return true }
            guard let type = node.type, passiveTypes.contains(type) else { return false }
            return node.children.allSatisfy(passive)
        }
        guard passive(root), cards.count == 1, let card = cards[0] else { return false }
        return abs(card.minX - screen.minX) <= 1 && abs(card.minY - screen.minY) <= 1
            && abs(card.width - screen.width) <= 1 && abs(card.height - screen.height) <= 1
    }

    /// The read for the acted-on app failed only because another application was in front.
    static func frontApplicationChanged(_ error: any Error, udid: String) -> Bool {
        guard let native = error as? AgentModeNativeFailure, native.response.quarantine == nil else { return false }
        return AgentModeObservationEvidence(native.response)?.captureInstruction(udid: udid) != nil
    }

    /// The agent named the app it expects, or two apps share the screen: the capture stays with
    /// the app that was acted on.
    static func follows(assertedPID: Int32?, splitView: Bool) -> Bool {
        assertedPID == nil && !splitView
    }
}
