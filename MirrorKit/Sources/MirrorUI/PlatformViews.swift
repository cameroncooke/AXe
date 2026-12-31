import MirrorCore
import MirrorSession
import SwiftUI
import WebKit

/// The views only a platform can draw, for the screens that need one. The iOS app and the Mac app
/// each set `MirrorPlatformViews.current` once, beside `MirrorPlatform.current`. A view that a
/// platform leaves out is simply not offered: a Mac has no camera scanner and no touch trackpad.
@MainActor
public struct MirrorPlatformViews {
    public static var current = MirrorPlatformViews()

    /// A session's surface, placed in SwiftUI.
    public var surface: (StreamSession) -> AnyView = { _ in AnyView(Color.black) }
    /// A trackpad that moves the simulator's pointer, where the device is touched.
    public var trackpad: ((SimulatorPointer) -> AnyView)?
    /// A camera that reads a pairing code: whether it is running, and what to do with a code.
    public var codeScanner: ((Bool, @escaping (String) -> Void) -> AnyView)?
    /// The video of how to trust this device's installs, which goes on playing over Settings.
    public var makeTutorial: (() -> any MirrorTutorial)?

    public init() {}
}

/// A tutorial video the platform plays: the screen starts and stops it and gives it a place.
@MainActor
public protocol MirrorTutorial: AnyObject {
    /// False when this build has no video to show.
    var available: Bool { get }
    func play()
    func stop()
    /// The video at its own shape, to be given a place in the layout.
    var view: AnyView { get }
}

// The few modifiers iOS and macOS spell differently. Features call these, so that none of them
// has a platform condition of its own.

/// The margin a grouped list gives its cards at each side, for a list whose margins are set for
/// it (`ScreenBalance.listSides`): they stand in for the list's own.
public enum GroupedListMargin {
    public static func usual(compact: Bool) -> CGFloat {
        #if os(iOS)
        compact ? 16 : 20
        #else
        0
        #endif
    }
}

/// A web view, placed in SwiftUI.
public struct WebPage: View {
    private let web: WKWebView
    public init(_ web: WKWebView) { self.web = web }
    public var body: some View { Placed(web: web) }

    #if os(iOS)
    private struct Placed: UIViewRepresentable {
        let web: WKWebView
        func makeUIView(context: Context) -> WKWebView { web }
        func updateUIView(_ view: WKWebView, context: Context) {}
    }
    #else
    private struct Placed: NSViewRepresentable {
        let web: WKWebView
        func makeNSView(context: Context) -> WKWebView { web }
        func updateNSView(_ view: WKWebView, context: Context) {}
    }
    #endif
}

public extension View {
    /// The size of a sheet that holds a page to read or fill in. iOS gives a sheet its size; a
    /// Mac's sheet is as small as its content lets it be.
    func pageSheetSize() -> some View {
        #if os(iOS)
        self
        #else
        frame(minWidth: 480, idealWidth: 520, minHeight: 640, idealHeight: 680)
        #endif
    }

    /// A row of a list that is a button and reads as a row: iOS draws it so; a Mac draws a
    /// button in a list as a push button unless told otherwise.
    func rowButton() -> some View {
        #if os(iOS)
        foregroundStyle(.primary)
        #else
        buttonStyle(.plain)
        #endif
    }

    /// A navigation title in the bar, not large above the content.
    func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// A grouped list: inset cards on iOS, the Mac's inset list on macOS.
    func groupedList() -> some View {
        #if os(iOS)
        listStyle(.insetGrouped)
        #else
        listStyle(.inset)
        #endif
    }

    /// The rows of a grouped list. iOS draws each group as a card; the Mac's list draws a line under
    /// every row, which these rows, each a card of its own, do not want.
    func groupedRows() -> some View {
        #if os(iOS)
        self
        #else
        listRowSeparator(.hidden)
        #endif
    }

    /// The way out of a screen that fills the display: a Close button in the bar. A Mac's window
    /// has its own.
    @ViewBuilder
    func closeItem(_ close: @escaping () -> Void) -> some View {
        #if os(iOS)
        toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Close", systemImage: "xmark", action: close)
                    .accessibilityIdentifier("stream.close")
            }
        }
        #else
        self
        #endif
    }

    /// A field for an ID copied from somewhere: as typed, with no capitals or corrections put in.
    func plainEntry() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
        #else
        autocorrectionDisabled()
        #endif
    }

    /// A field for a pairing code: capitals, no corrections, and the plain keyboard.
    func codeEntry() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.characters).autocorrectionDisabled().keyboardType(.asciiCapable).submitLabel(.go)
        #else
        autocorrectionDisabled()
        #endif
    }

    /// A picker whose choices are on a screen of their own on iOS, and in a menu on macOS.
    func drillDownPicker() -> some View {
        #if os(iOS)
        pickerStyle(.navigationLink)
        #else
        pickerStyle(.menu)
        #endif
    }

    /// Hides the status bar and the home indicator, where there are any.
    func hidesSystemChrome() -> some View {
        #if os(iOS)
        statusBarHidden().persistentSystemOverlays(.hidden)
        #else
        self
        #endif
    }

    /// Covers the whole screen with a view on iOS; on macOS, where a window is the screen, a sheet.
    func covers<Item: Identifiable, Content: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item, content: content)
        #endif
    }
}

public extension ToolbarItemPlacement {
    /// The trailing end of the bar at the top.
    static var barTrailing: ToolbarItemPlacement {
        #if os(iOS)
        .topBarTrailing
        #else
        .primaryAction
        #endif
    }
}

public extension Color {
    /// The fill of a text field drawn by hand.
    static var fieldBackground: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    /// The background behind grouped content.
    static var groupedBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
}
