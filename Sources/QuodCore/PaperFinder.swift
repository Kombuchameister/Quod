import AppKit
import ApplicationServices
import UniformTypeIdentifiers

/// Finds the document shown in a window and reads all of it in the background: from its file, from its address when that is a PDF,
/// or from the text the app offers to accessibility tools. Nothing is scrolled, clicked or brought to the front.
public actor PaperFinder {
    public struct Found: Sendable { public var paper: Paper?; public var note: String? }

    private var kept: [(key: String, paper: Paper)] = []
    public init() {}

    public func paper(in window: WindowInfo?) async -> Found {
        guard let window else { return Found(note: "No window was found under the selection, so only the selection was read.") }
        let element = Accessible.window(window)
        // Newer versions of macOS can allow this for some apps only, so being untrusted in general doesn't settle it.
        guard element != nil || AXIsProcessTrusted() else {
            return Found(note: "Quod may not read \(window.app)'s document until Accessibility is allowed, so only what is on screen was read.")
        }
        var address = element?.address
        if address == nil, let element { address = element.webArea?.url }

        if let address, address.isFileURL {
            let changed = (try? address.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let key = "\(address.path)|\(changed?.timeIntervalSince1970 ?? 0)"
            if let paper = keep(key, { Paper(file: address) ?? Self.textFile(address) }) { return Found(paper: paper) }
        }
        let onWeb = address.flatMap { ["http", "https"].contains($0.scheme ?? "") ? $0 : nil }
        var tried = false
        if let onWeb, let element, Self.looksLikePDF(onWeb) || element.showsChromePDF {
            tried = true
            if let paper = await fetched(onWeb) { return Found(paper: paper) }
        }
        if let element, let paper = await readText(of: element, title: onWeb?.host() ?? window.app) {
            return Found(paper: paper, note: tried ? "The PDF itself couldn't be fetched, perhaps because it needs a sign-in; its text was read from \(window.app)." : nil)
        }
        return Found(note: "\(window.app) doesn't say which document it shows, so only what is on screen was read.")
    }

    private func keep(_ key: String, _ make: () -> Paper?) -> Paper? {
        if let paper = kept.first(where: { $0.key == key })?.paper { return paper }
        guard let paper = make() else { return nil }
        kept = Array((kept + [(key, paper)]).suffix(3))
        return paper
    }

    private static func textFile(_ url: URL) -> Paper? {
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .text) || url.pathExtension == "tex",
              let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty, text.utf8.count < 3_000_000 else { return nil }
        return Paper(title: url.lastPathComponent, pages: [text])
    }

    static func looksLikePDF(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.hasSuffix(".pdf") || path.contains("/pdf/") || path.hasSuffix("/pdf")
    }

    /// The PDF at an address the browser already shows, kept in memory only.
    private func fetched(_ url: URL) async -> Paper? {
        if let paper = kept.first(where: { $0.key == url.absoluteString })?.paper { return paper }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 40
        guard let (data, response) = try? await URLSession(configuration: configuration).data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let name = response.suggestedFilename ?? url.lastPathComponent
        return keep(url.absoluteString) { Paper(data: data, title: name) }
    }

    private func readText(of element: Accessible, title: String) async -> Paper? {
        // A browser starts to describe a page only once it is asked, so the first answer may be empty.
        for attempt in 0..<4 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(500)) }
            let pages = (element.webArea ?? element).pages()
            if pages.reduce(0, { $0 + $1.count }) > 400 { return Paper(title: title, pages: pages) }
        }
        return nil
    }
}

/// A thin cover over the accessibility calls Quod needs.
struct Accessible {
    let element: AXUIElement

    static func window(_ info: WindowInfo) -> Accessible? {
        let app = AXUIElementCreateApplication(info.pid)
        AXUIElementSetMessagingTimeout(app, 3)
        let whole = Accessible(element: app)
        let windows = whole.elements(kAXWindowsAttribute) + [kAXFocusedWindowAttribute, kAXMainWindowAttribute].compactMap(whole.child)
        func distance(_ window: Accessible) -> CGFloat {
            guard let frame = window.frame else { return .infinity }
            return abs(frame.minX - info.bounds.minX) + abs(frame.minY - info.bounds.minY) + abs(frame.width - info.bounds.width) + abs(frame.height - info.bounds.height)
        }
        guard let nearest = windows.min(by: { distance($0) < distance($1) }), distance(nearest) < 12 else { return nil }
        return nearest
    }

    func value(_ name: String) -> CFTypeRef? {
        var found: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
    }
    func string(_ name: String) -> String? { value(name) as? String }
    func child(_ name: String) -> Accessible? {
        guard let found = value(name), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return Accessible(element: found as! AXUIElement)
    }
    func elements(_ name: String) -> [Accessible] { (value(name) as? [AXUIElement] ?? []).map(Accessible.init) }
    var role: String { string(kAXRoleAttribute) ?? "" }

    var frame: CGRect? {
        guard let position = value(kAXPositionAttribute), let size = value(kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var (point, extent) = (CGPoint.zero, CGSize.zero)
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }

    var address: URL? { string(kAXDocumentAttribute).flatMap { URL(string: $0) } }
    var url: URL? { value(kAXURLAttribute) as? URL }

    /// The largest web page in this window, looked for near the top of its tree.
    var webArea: Accessible? { search(limit: 1500) { $0.role == "AXWebArea" && $0.string(kAXSubroleAttribute) == nil } }

    /// Whether Chrome's own PDF viewer is in this window.
    var showsChromePDF: Bool { search(limit: 1500) { $0.role == "AXWebArea" && $0.url?.host() == "mhjfbmdgcfjbbpaeojofohoefgiehjai" } != nil }

    private func search(limit: Int, _ matches: (Accessible) -> Bool) -> Accessible? {
        var queue = [self], next = 0
        while next < queue.count, next < limit {
            let item = queue[next]
            next += 1
            if matches(item) { return item }
            queue += item.elements(kAXChildrenAttribute)
        }
        return nil
    }

    /// All text under this element, split where a PDF viewer names a page.
    func pages() -> [String] {
        var pages: [[String]] = [[]]
        var visited = 0
        let deadline = Date().addingTimeInterval(12)
        let names = [kAXRoleAttribute, kAXValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute, kAXChildrenAttribute] as CFArray
        func visit(_ element: AXUIElement, depth: Int) {
            visited += 1
            guard visited < 60_000, depth < 80, visited % 200 != 0 || Date() < deadline else { return }
            var found: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(), &found) == .success, let values = found as? [Any], values.count == 5 else { return }
            if values[0] as? String == kAXStaticTextRole {
                if let text = values[1] as? String, !text.isEmpty { pages[pages.count - 1].append(text) }
                return
            }
            for name in [values[2], values[3]] {
                if let name = name as? String, name.range(of: #"^Page \d+$"#, options: .regularExpression) != nil, !pages[pages.count - 1].isEmpty { pages.append([]) }
            }
            for child in values[4] as? [AXUIElement] ?? [] { visit(child, depth: depth + 1) }
        }
        visit(element, depth: 0)
        return pages.map { $0.joined(separator: "\n") }.filter { !$0.isEmpty }
    }
}
