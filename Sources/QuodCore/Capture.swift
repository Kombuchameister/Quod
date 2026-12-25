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
    /// macOS takes well under a second for each picture. If two programs take one at the same moment, neither may ever get it, nor any later
    /// one, until one of the two quits.
    static let limit = 8.0
    static let late = "macOS gave no picture of the screen within \(Int(limit)) seconds. Quit Quod and open it again, then try once more."

    /// What stands in `rect`, and the whole window under it. Neither moves, scrolls nor activates anything.
    public static func images(of rect: CGRect, window: WindowInfo?) async throws -> (selection: CGImage, window: CGImage?) {
        let content = try await waiting(limit, late) { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        guard let display = content.displays.max(by: { area($0.frame.intersection(rect)) < area($1.frame.intersection(rect)) }) else {
            throw QuodError("The screen of the selection was not found.")
        }
        let own = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let part = rect.intersection(display.frame).offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        guard part.width >= 4, part.height >= 4 else { throw QuodError("The selection is too small.") }
        let shown = window.flatMap { info in content.windows.first { $0.windowID == info.id } }
        return try await pictures(selection: { try await shot(filter, size: part.size, source: part) },
                                  window: { try await shown.asyncFlatMap { try await shot(SCContentFilter(desktopIndependentWindow: $0), size: $0.frame.size, source: nil) } })
    }

    /// Both pictures, taken at once. A check can do without the one of the window, so that may fail or be late.
    static func pictures(within seconds: Double = limit, selection: @escaping @Sendable () async throws -> CGImage,
                         window: @escaping @Sendable () async throws -> CGImage?) async throws -> (selection: CGImage, window: CGImage?) {
        async let whole = try? waiting(seconds, late, window)
        let part = try await waiting(seconds, late, selection)
        return (part, await whole ?? nil)
    }

    /// What `work` gives, or an error with this message once the time is over. Work that never ends does not end when it is cancelled
    /// either, so it is left behind and not waited for.
    static func waiting<T>(_ seconds: Double, _ message: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let answer = FirstAnswer<T>()
        let task = Task { do { answer.give(.success(try await work())) } catch { answer.give(.failure(error)) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { answer.give(.failure(QuodError(message))) }
        defer { task.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { answer.wait($0) }
        } onCancel: {
            answer.give(.failure(CancellationError()))
        }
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

/// Hands on the first answer it is given, and no later one.
private final class FirstAnswer<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Result<T, Error>?
    private var waiting: CheckedContinuation<T, Error>?

    func give(_ result: Result<T, Error>) {
        let asked: CheckedContinuation<T, Error>? = lock.withLock {
            guard answer == nil else { return nil }
            answer = result
            defer { waiting = nil }
            return waiting
        }
        asked?.resume(with: result)
    }

    func wait(_ continuation: CheckedContinuation<T, Error>) {
        let known: Result<T, Error>? = lock.withLock {
            if answer == nil { waiting = continuation }
            return answer
        }
        if let known { continuation.resume(with: known) }
    }
}

extension Optional {
    func asyncFlatMap<T>(_ transform: (Wrapped) async throws -> T?) async rethrows -> T? {
        guard let self else { return nil }
        return try await transform(self)
    }
}
