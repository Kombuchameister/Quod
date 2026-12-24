import AppKit
import ScreenCaptureKit

/// A window on screen, frontmost first in `WindowInfo.all`. Rectangles count from the top left of the main display.
public struct WindowInfo: Sendable {
    public var id: CGWindowID
    public var pid: pid_t
    public var app: String
    public var bounds: CGRect

    public static var all: [WindowInfo] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let id = info[kCGWindowNumber as String] as? CGWindowID, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let box = info[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: box) else { return nil }
            return WindowInfo(id: id, pid: pid, app: info[kCGWindowOwnerName as String] as? String ?? "", bounds: bounds)
        }
    }

    /// The window that shows at the middle of `rect`, leaving out Quod's own.
    public static func under(_ rect: CGRect) -> WindowInfo? {
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        return all.first { $0.pid != getpid() && $0.bounds.contains(middle) }
    }
}

public enum Capture {
    /// What stands in `rect`, and the whole window under it. Neither moves, scrolls nor activates anything.
    public static func images(of rect: CGRect, window: WindowInfo?) async throws -> (selection: CGImage, window: CGImage?) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.max(by: { area($0.frame.intersection(rect)) < area($1.frame.intersection(rect)) }) else {
            throw QuodError("The screen of the selection was not found.")
        }
        let own = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let part = rect.intersection(display.frame).offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        guard part.width >= 4, part.height >= 4 else { throw QuodError("The selection is too small.") }
        async let whole = window.asyncFlatMap { info in
            guard let shown = content.windows.first(where: { $0.windowID == info.id }) else { return nil as CGImage? }
            let filter = SCContentFilter(desktopIndependentWindow: shown)
            return try? await shot(filter, size: shown.frame.size, source: nil)
        }
        let selection = try await shot(filter, size: part.size, source: part)
        return (selection, await whole)
    }

    private static func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }

    private static func shot(_ filter: SCContentFilter, size: CGSize, source: CGRect?) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        if let source { configuration.sourceRect = source }
        configuration.width = max(1, Int(size.width * scale))
        configuration.height = max(1, Int(size.height * scale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}

extension Optional {
    func asyncFlatMap<T>(_ transform: (Wrapped) async -> T?) async -> T? {
        guard let self else { return nil }
        return await transform(self)
    }
}
