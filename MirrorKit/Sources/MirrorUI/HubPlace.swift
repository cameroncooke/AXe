import MirrorProtocol
import SwiftUI

/// Where a person can go on a Mac they have connected to.
public enum HubPlace: Hashable {
    case simulators
    /// Every simulator on the Mac, one row away from the Simulators screen.
    case allSimulators
    /// An app's builds, by its bundle ID.
    case app(String)
    /// One build, by its ID.
    case build(String)
    /// All the builds of one of an app's groups.
    case group(MirrorBuildGroupPlace)
    /// The one-time setup that lets this device install builds.
    case setup
    /// The section the platform adds (`HubDoor`).
    case door
    /// One of the further sections, by its place among them.
    case more(Int)
}

/// A section a platform adds to a Mac's screen, beside Simulators and Apps: the iPhone app's
/// Developer VPN. The shared screen draws its row and gives its content a place; what it does
/// is the platform's.
public struct HubDoor {
    public var title: String
    public var icon: String
    public var tint: Color
    /// A few words for its row: "Off", "Connected".
    public var status: () -> AnyView
    public var content: () -> AnyView

    public init(title: String, icon: String, tint: Color, status: @escaping () -> AnyView, content: @escaping () -> AnyView) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.status = status
        self.content = content
    }
}
