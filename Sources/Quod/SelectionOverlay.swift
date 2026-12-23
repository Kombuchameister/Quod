import AppKit

/// Dims the screens and lets the user drag a rectangle, without activating Quod: the app being read stays in front.
@MainActor
final class SelectionOverlay {
    private var panels: [OverlayPanel] = []
    private var views: [SelectionView] = []
    private var finish: (((rect: CGRect, mode: Shortcut.Command)?) -> Void)?
    private var currentMode: Shortcut.Command = .check
    var isShown: Bool { !panels.isEmpty }

    /// The selected rectangle (from top left of main display) and active mode; nil if cancelled.
    func select(initialMode: Shortcut.Command = .check) async -> (rect: CGRect, mode: Shortcut.Command)? {
        guard !isShown else { return nil }
        currentMode = initialMode
        return await withCheckedContinuation { done in
            finish = { done.resume(returning: $0) }
            for screen in NSScreen.screens {
                let panel = OverlayPanel(screen: screen)
                let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
                view.mode = initialMode
                view.onToggleMode = { [weak self] in
                    guard let self else { return }
                    self.currentMode = self.currentMode == .check ? .plot : .check
                    for v in self.views {
                        v.mode = self.currentMode
                        v.needsDisplay = true
                    }
                }
                view.done = { [weak self] rect in
                    guard let self else { return }
                    let mode = self.currentMode
                    self.close(rect.map { (rect: Self.fromTopLeft($0.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)), mode: mode) })
                }
                panel.contentView = view
                panels.append(panel)
                views.append(view)
                panel.orderFrontRegardless()
            }
            // The view takes the keys (Esc, Tab, and the space bar while dragging) from the start, not only once clicked.
            panels.forEach { $0.makeFirstResponder($0.contentView) }
            let mouse = NSEvent.mouseLocation
            (panels.first { $0.frame.contains(mouse) } ?? panels.first)?.makeKey()
            NSCursor.crosshair.set()
        }
    }

    func cancel() { if isShown { close(nil) } }

    private func close(_ result: (rect: CGRect, mode: Shortcut.Command)?) {
        let done = finish
        finish = nil
        panels.forEach { $0.orderOut(nil) }
        panels = []
        views = []
        NSCursor.arrow.set()
        done?(result)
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
    var mode: Shortcut.Command = .check
    var onToggleMode: (() -> Void)?
    private var selection: DragSelection?
    private var selected: CGRect?
    private var pointerLocation: CGPoint?
    private var isMoving = false

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityLabel() -> String? { "Select maths. Hold the space bar to move the selection. Press Tab to switch between Check and Plot." }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.22).setFill()
        bounds.fill()
        if let selected {
            NSColor.clear.setFill()
            selected.fill(using: .copy)
            NSColor.controlAccentColor.setStroke()
            let edge = NSBezierPath(rect: selected.insetBy(dx: -0.75, dy: -0.75))
            edge.lineWidth = 1.5
            edge.stroke()
            drawHUD(near: selected)
        } else if let point = pointerLocation {
            drawHUD(near: CGRect(origin: point, size: .zero))
        } else {
            drawHUD(near: CGRect(x: bounds.midX, y: bounds.maxY - 64, width: 0, height: 0))
        }
    }

    private func drawHUD(near anchor: CGRect) {
        let modeName = mode == .check ? "Check" : "Plot"
        let otherName = mode == .check ? "Plot" : "Check"
        let label = "\(modeName)  ·  Space to move  ·  Tab for \(otherName)  ·  Esc to cancel"
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let textSize = (label as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 12, padY: CGFloat = 6
        let pillSize = CGSize(width: textSize.width + padX * 2, height: textSize.height + padY * 2)
        var x = anchor.minX
        var y = anchor.maxY + 10
        if y + pillSize.height > bounds.maxY - 10 {
            y = anchor.minY - pillSize.height - 10
        }
        x = min(max(x, bounds.minX + 10), bounds.maxX - pillSize.width - 10)
        y = min(max(y, bounds.minY + 10), bounds.maxY - pillSize.height - 10)
        let pillRect = CGRect(origin: CGPoint(x: x, y: y), size: pillSize)
        let path = NSBezierPath(roundedRect: pillRect, xRadius: pillSize.height / 2, yRadius: pillSize.height / 2)
        NSColor.black.withAlphaComponent(0.76).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.22).setStroke()
        path.lineWidth = 0.75
        path.stroke()
        (label as NSString).draw(at: CGPoint(x: pillRect.minX + padX, y: pillRect.minY + padY), withAttributes: attrs)
    }

    override func mouseMoved(with event: NSEvent) {
        pointerLocation = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) { selection = DragSelection(at: convert(event.locationInWindow, from: nil)) }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointerLocation = point
        selection?.drag(to: point, moving: isMoving, within: bounds)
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
        if event.keyCode == 48 {
            if let onToggleMode {
                onToggleMode()
            } else {
                mode = mode == .check ? .plot : .check
                needsDisplay = true
            }
        }
    }
    override func keyUp(with event: NSEvent) { if event.keyCode == 49 { isMoving = false } }
    override func cancelOperation(_ sender: Any?) { done(nil) }
}
