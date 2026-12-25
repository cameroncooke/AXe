import AppKit

/// A picture of one of the app's own windows, drawn by the app itself, for the screenshot tool.
/// It needs no screen recording permission, at the cost of the window's shadow and the blur behind the menu.
enum Snapshot {
    /// A window as the window server shows it, video included, which the app drawing itself cannot
    /// give. macOS lets an app take its own windows with no permission. Nil where it will not.
    @MainActor static func served(_ window: NSWindow) -> Data? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        // This window alone, at the display's own resolution.
        guard let image = capture(.null, 1 << 3, UInt32(window.windowNumber), 1 << 3)?.takeRetainedValue(), image.width > 1 else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    @MainActor static func write(_ window: NSWindow, to file: URL, backdrop: NSColor? = nil) {
        guard let view = window.contentView?.superview ?? window.contentView else { return }
        write(view, to: file, backdrop: backdrop, radius: backdrop == nil ? 0 : 12)
    }

    @MainActor static func write(_ view: NSView, to file: URL, backdrop: NSColor? = nil, radius: CGFloat = 0, inset: CGFloat = 0) {
        view.layoutSubtreeIfNeeded()
        guard let drawn = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: drawn)
        var result = drawn
        if let backdrop {
            // The menu's own background is the desktop blurred, which only the window server can draw.
            let size = NSSize(width: view.bounds.width + inset * 2, height: view.bounds.height + inset * 2)
            let scale = CGFloat(drawn.pixelsWide) / max(view.bounds.width, 1)
            guard let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            canvas.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                backdrop.setFill()
                NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: radius, yRadius: radius).fill()
            }
            drawn.draw(in: NSRect(x: inset, y: inset, width: view.bounds.width, height: view.bounds.height))
            NSGraphicsContext.restoreGraphicsState()
            result = canvas
        }
        try? result.representation(using: .png, properties: [:])?.write(to: file)
    }
}
