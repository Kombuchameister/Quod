import AppKit

/// macOS shows the resize arrows only for the window that has the keyboard, and Quod's windows leave that with the paper.
/// This shows them anyway, without taking anything from the paper.
final class EdgeCursors: NSResponder {
    enum Edge: Equatable {
        case top, bottom, left, right, topLeft, topRight, bottomLeft, bottomRight
    }

    /// The edge or corner that a drag starting here would move, in a window of this size counted from its bottom left.
    static func edge(at point: CGPoint, in size: CGSize) -> Edge? {
        let (side, corner): (CGFloat, CGFloat) = (5, 12)
        guard CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1).contains(point) else { return nil }
        let (left, right) = (point.x < side, point.x > size.width - side)
        let (bottom, top) = (point.y < side, point.y > size.height - side)
        let (nearLeft, nearRight) = (point.x < corner, point.x > size.width - corner)
        let (nearBottom, nearTop) = (point.y < corner, point.y > size.height - corner)
        if (top && nearLeft) || (left && nearTop) { return .topLeft }
        if (top && nearRight) || (right && nearTop) { return .topRight }
        if (bottom && nearLeft) || (left && nearBottom) { return .bottomLeft }
        if (bottom && nearRight) || (right && nearBottom) { return .bottomRight }
        return left ? .left : right ? .right : bottom ? .bottom : top ? .top : nil
    }

    private var isShowing = false

    /// Lets an app that is not the active one set the cursor. There is no public call for it; should this one go, the arrows just don't appear.
    private static let allowCursorInBackground: Void = {
        typealias Connection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let loaded = dlopen(nil, RTLD_NOW)
        guard let connection = dlsym(loaded, "_CGSDefaultConnection"), let set = dlsym(loaded, "CGSSetConnectionProperty") else { return }
        let id = unsafeBitCast(connection, to: Connection.self)()
        _ = unsafeBitCast(set, to: SetProperty.self)(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()

    func watch(_ view: NSView) {
        _ = Self.allowCursorInBackground
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { follow(event) }
    override func mouseMoved(with event: NSEvent) { follow(event) }

    override func mouseExited(with event: NSEvent) {
        if isShowing { NSCursor.arrow.set() }
        isShowing = false
    }

    private func follow(_ event: NSEvent) {
        guard let window = event.window, !window.isKeyWindow else { return }
        if let edge = Self.edge(at: event.locationInWindow, in: window.frame.size) {
            Self.cursor(for: edge).set()
            isShowing = true
        } else if isShowing {
            NSCursor.arrow.set()
            isShowing = false
        }
    }

    private static func cursor(for edge: Edge) -> NSCursor {
        guard #available(macOS 15, *) else {
            return edge == .top || edge == .bottom ? .resizeUpDown : .resizeLeftRight
        }
        let position: NSCursor.FrameResizePosition = switch edge {
        case .top: .top
        case .bottom: .bottom
        case .left: .left
        case .right: .right
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        }
        return .frameResize(position: position, directions: .all)
    }
}
