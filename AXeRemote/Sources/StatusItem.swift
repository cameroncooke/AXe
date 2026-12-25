import AppKit
import RemoteCore
import SwiftUI

/// The icon in the menu bar and the panel under it.
///
/// The glyph is a template image, so macOS draws it to suit the menu bar. The state is a small dot
/// over its corner: none when on, green when a device or Xcode is connected, blue and breathing while in
/// use, amber when something needs a look.
@MainActor
final class StatusItemController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let dot = NSView(frame: NSRect(x: 0, y: 0, width: 6, height: 6))
    private var panel: MenuPanel?
    private var monitors: [Any] = []
    private var shown = IconState.off

    init(model: AppModel) {
        self.model = model
        super.init()
        // Without its icon the app cannot be reached. A new person always gets it; after that, hiding it
        // (in System Settings, or by dragging it off the menu bar) is theirs to do.
        if !model.settings.welcomed { item.isVisible = true }
        guard let button = item.button else { return }
        button.image = Self.glyph()
        button.target = self
        button.action = #selector(toggle)
        button.setAccessibilityLabel("AXe")
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.isHidden = true
        button.addSubview(dot)
        follow()
    }

    var isVisible: Bool { item.isVisible }

    /// True when the app wants its icon shown and macOS has not put it in the menu bar: since macOS 26 each app
    /// has a switch under System Settings > Menu Bar > Allow in the Menu Bar, and with it off the icon is never
    /// placed. An icon that was placed sits near the top of a screen, even while the menu bar is tucked away.
    var isHiddenBySystem: Bool {
        guard item.isVisible, let window = item.button?.window else { return false }
        if window.occlusionState.contains(.visible) { return false }
        let centre = NSPoint(x: window.frame.midX, y: window.frame.midY)
        return !NSScreen.screens.contains { $0.frame.minX...$0.frame.maxX ~= centre.x && centre.y > $0.frame.midY }
    }

    /// For the screenshot tool: the open menu, and beside it (as name-icon.png) the icon in the menu bar.
    func snapshot(to file: URL) {
        if let panel { Snapshot.write(panel, to: file, backdrop: .windowBackgroundColor) }
        guard let button = item.button else { return }
        let icon = file.deletingPathExtension().lastPathComponent + "-icon.png"
        Snapshot.write(button, to: file.deletingLastPathComponent().appending(path: icon), backdrop: .windowBackgroundColor, radius: 6, inset: 5)
    }

    private static func glyph() -> NSImage {
        let renderer = ImageRenderer(content: ServiceKind.server.glyph(size: 18, weight: 1.3).foregroundStyle(.black))
        renderer.scale = 3
        let image = renderer.nsImage ?? NSImage(systemSymbolName: "macbook.and.iphone", accessibilityDescription: nil) ?? NSImage()
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }

    /// Redraws the icon each time what it shows changes.
    private func follow() {
        withObservationTracking {
            let menu = model.controller.presentation()
            var state = menu.icon
            if state == .working, !model.settings.showsActivityInIcon { state = .connected }
            apply(state, summary: menu.summary)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    private func apply(_ state: IconState, summary: String) {
        guard let button = item.button else { return }
        button.toolTip = "AXe: \(summary)"
        button.setAccessibilityValue(summary)
        button.appearsDisabled = state == .off
        let bounds = button.bounds
        dot.frame.origin = NSPoint(x: bounds.midX + 4.5, y: button.isFlipped ? bounds.midY - 10 : bounds.midY + 4)
        dot.isHidden = state == .off || state == .on
        let colour: NSColor = switch state {
        case .attention: .systemOrange
        case .connected: .systemGreen
        default: .systemBlue
        }
        dot.layer?.backgroundColor = colour.cgColor
        guard state != shown else { return }
        shown = state
        dot.layer?.removeAnimation(forKey: "pulse")
        if state == .working, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.3
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            dot.layer?.add(pulse, forKey: "pulse")
        }
    }

    // MARK: The panel

    @objc func toggle() {
        if panel == nil { open() } else { close() }
    }

    func open() {
        guard panel == nil, let button = item.button else { return }
        let panel = MenuPanel(contentRect: NSRect(x: 0, y: 0, width: MenuView.width, height: 300),
                              styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }

        let material = NSVisualEffectView()
        material.material = .menu
        material.blendingMode = .behindWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 12
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        let menu = MenuView(dismiss: { [weak self] in self?.close() })
            .environment(model)
            .onSize { [weak self] size in self?.fit(size) }
        let host = NSHostingView(rootView: menu)
        host.translatesAutoresizingMaskIntoConstraints = false
        material.addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: material.topAnchor),
            host.leadingAnchor.constraint(equalTo: material.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: material.trailingAnchor),
        ])
        panel.contentView = material
        self.panel = panel
        fit(host.fittingSize)
        button.highlight(true)
        panel.makeKeyAndOrderFront(nil)

        // A click anywhere else puts the panel away, as it does a menu.
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            Task { @MainActor in self?.close() }
        }) { monitors.append(outside) }
        // A device that connected since the menu was last open may have set up its Developer VPN.
        Task { await model.controller.refreshDevicesAndSetup() }
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        item.button?.highlight(false)
        panel.delegate = nil
        panel.orderOut(nil)
    }

    /// Keeps the panel exactly as tall as what it shows, hanging from the icon.
    private func fit(_ size: CGSize) {
        guard let panel, let button = item.button, let window = button.window, size.height > 0 else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let width = MenuView.width
        let x = min(max(anchor.midX - width / 2, screen.minX + 8), screen.maxX - width - 8)
        panel.setFrame(NSRect(x: x, y: anchor.minY - 5 - size.height, width: width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    func windowDidResignKey(_ notification: Notification) {
        // A click on the icon itself is its own toggle: let that happen first.
        Task { @MainActor [weak self] in
            guard let self, let panel = self.panel, !panel.isKeyWindow else { return }
            if NSEvent.pressedMouseButtons == 0 { self.close() }
        }
    }
}

final class MenuPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
