import AppKit

/// Dims the screens and lets the user drag a rectangle, without activating Quod: the app being read stays in front.
@MainActor
final class SelectionOverlay {
    private var panels: [OverlayPanel] = []
    private var finish: ((CGRect?) -> Void)?
    var isShown: Bool { !panels.isEmpty }

    /// The selected rectangle, counted from the top left of the main display; nil if cancelled.
    func select() async -> CGRect? {
        guard !isShown else { return nil }
        return await withCheckedContinuation { done in
            finish = { done.resume(returning: $0) }
            for screen in NSScreen.screens {
                let panel = OverlayPanel(screen: screen)
                let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
                view.done = { [weak self] rect in
                    self?.close(rect.map { Self.fromTopLeft($0.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)) })
                }
                panel.contentView = view
                panels.append(panel)
                panel.orderFrontRegardless()
            }
            // The view takes the keys (Esc, and the space bar while dragging) from the start, not only once clicked.
            panels.forEach { $0.makeFirstResponder($0.contentView) }
            let mouse = NSEvent.mouseLocation
            (panels.first { $0.frame.contains(mouse) } ?? panels.first)?.makeKey()
            NSCursor.crosshair.set()
        }
    }

    func cancel() { if isShown { close(nil) } }

    private func close(_ rect: CGRect?) {
        let done = finish
        finish = nil
        panels.forEach { $0.orderOut(nil) }
        panels = []
        NSCursor.arrow.set()
        done?(rect)
    }

    static func fromTopLeft(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - rect.maxY, width: rect.width, height: rect.height)
    }
}

private final class OverlayPanel: NSPanel {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        setFrame(screen.frame, display: false)
    }
    override var canBecomeKey: Bool { true }
}

/// A rectangle being dragged out: from where the button went down to where the pointer is. While the space bar is held,
/// the pointer moves the whole rectangle instead, keeping its size, as in the macOS screenshot tool.
struct DragSelection {
    private(set) var anchor: CGPoint
    private(set) var corner: CGPoint

    init(at point: CGPoint) { (anchor, corner) = (point, point) }

    var rect: CGRect { CGRect(x: min(anchor.x, corner.x), y: min(anchor.y, corner.y), width: abs(corner.x - anchor.x), height: abs(corner.y - anchor.y)) }

    mutating func drag(to point: CGPoint, moving: Bool, within bounds: CGRect) {
        let point = CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
        guard moving else { corner = point; return }
        // The rectangle stops at the edges of the screen without changing size.
        let rect = rect
        let dx = min(max(point.x - corner.x, bounds.minX - rect.minX), bounds.maxX - rect.maxX)
        let dy = min(max(point.y - corner.y, bounds.minY - rect.minY), bounds.maxY - rect.maxY)
        (anchor.x, anchor.y, corner.x, corner.y) = (anchor.x + dx, anchor.y + dy, corner.x + dx, corner.y + dy)
    }
}

final class SelectionView: NSView {
    var done: (CGRect?) -> Void = { _ in }
    private var selection: DragSelection?
    private var selected: CGRect?
    private var isMoving = false

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityLabel() -> String? { "Select maths. Hold the space bar to move the selection." }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.22).setFill()
        bounds.fill()
        guard let selected else { return }
        NSColor.clear.setFill()
        selected.fill(using: .copy)
        NSColor.controlAccentColor.setStroke()
        let edge = NSBezierPath(rect: selected.insetBy(dx: -0.75, dy: -0.75))
        edge.lineWidth = 1.5
        edge.stroke()
    }

    override func mouseDown(with event: NSEvent) { selection = DragSelection(at: convert(event.locationInWindow, from: nil)) }

    override func mouseDragged(with event: NSEvent) {
        selection?.drag(to: convert(event.locationInWindow, from: nil), moving: isMoving, within: bounds)
        selected = selection?.rect
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        // A click without a drag leaves the overlay up, so a slip doesn't cancel.
        guard let rect = selected, rect.width >= 8, rect.height >= 8 else { (selection, selected) = (nil, nil); needsDisplay = true; return }
        done(rect)
    }

    override func rightMouseDown(with event: NSEvent) { done(nil) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { done(nil) }
        if event.keyCode == 49 { isMoving = true }
    }
    override func keyUp(with event: NSEvent) { if event.keyCode == 49 { isMoving = false } }
    override func cancelOperation(_ sender: Any?) { done(nil) }
}
