import AppKit
import ApplicationServices
import PDFKit
import UniformTypeIdentifiers

public struct AttachedPDFRecord: Sendable, Codable {
    public var sourceKey: String
    public var filePath: String
    public var bookmarkData: Data?
    public var updatedAt: Date

    public init(sourceKey: String, filePath: String, bookmarkData: Data? = nil, updatedAt: Date = Date()) {
        self.sourceKey = sourceKey
        self.filePath = filePath
        self.bookmarkData = bookmarkData
        self.updatedAt = updatedAt
    }
}

/// Persists user-attached PDF mappings across app launches.
public struct AttachedPDFStore: Sendable {
    public static var defaultFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return support.appending(path: "Quod/attached-pdfs.json")
    }

    public let fileURL: URL
    public let maxEntries: Int

    public init(fileURL: URL = Self.defaultFileURL, maxEntries: Int = 50) {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
    }

    public func allRecords() -> [AttachedPDFRecord] {
        guard let data = try? Data(contentsOf: fileURL),
              let records = try? Self.decoder.decode([AttachedPDFRecord].self, from: data) else {
            return []
        }
        return records
    }

    public func save(url: URL, for sourceKey: String) {
        guard !sourceKey.isEmpty else { return }
        let standardized = url.standardizedFileURL
        let bookmark = try? standardized.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        var records = allRecords()
        records.removeAll { $0.sourceKey == sourceKey }
        let record = AttachedPDFRecord(
            sourceKey: sourceKey,
            filePath: standardized.path,
            bookmarkData: bookmark,
            updatedAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.towardZero))
        )
        records.insert(record, at: 0)
        if records.count > maxEntries {
            records = Array(records.prefix(maxEntries))
        }
        write(records)
    }

    public func url(for sourceKey: String) -> URL? {
        guard !sourceKey.isEmpty else { return nil }
        var records = allRecords()
        guard let index = records.firstIndex(where: { $0.sourceKey == sourceKey }) else { return nil }
        let record = records[index]
        var resolved: URL?
        if let bookmark = record.bookmarkData {
            var isStale = false
            if let fromBookmark = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) {
                resolved = fromBookmark.standardizedFileURL
            }
        }
        let candidate = resolved ?? URL(fileURLWithPath: record.filePath).standardizedFileURL
        if FileManager.default.isReadableFile(atPath: candidate.path) {
            return candidate
        }
        records.remove(at: index)
        write(records)
        return nil
    }

    public func remove(for sourceKey: String) {
        let records = allRecords()
        let filtered = records.filter { $0.sourceKey != sourceKey }
        if filtered.count != records.count {
            write(filtered)
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func write(_ records: [AttachedPDFRecord]) {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try Self.encoder.encode(records)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Quod: failed to write attached PDF store: %@", error.localizedDescription)
        }
    }
}

/// Finds the document shown in a window and reads all of it in the background: from its file, from its address when that is a PDF,
/// from Zotero's library,
/// from an open PDF file descriptor via `lsof`, or from the text the app offers to accessibility tools.
/// Nothing is scrolled, clicked or brought to the front.
public actor PaperFinder {
    public struct Found: Sendable {
        public var paper: Paper?
        public var note: String?
        public var status: ContextStatus
        public var sourceKey: String?

        public init(paper: Paper? = nil, note: String? = nil, status: ContextStatus, sourceKey: String? = nil) {
            self.paper = paper
            self.note = note
            self.status = status
            self.sourceKey = sourceKey
        }
    }

    private var kept: [(key: String, paper: Paper)] = []
    private var attachedPapers: [String: Paper] = [:]
    private var attachedOrder: [String] = []
    private let attachedStore: AttachedPDFStore
    private let zotero = ZoteroLibrary()
    /// How many readings each app describes its pages for at the moment.
    private var describing: [pid_t: Int] = [:]

    public init(attachedStore: AttachedPDFStore = AttachedPDFStore()) {
        self.attachedStore = attachedStore
    }

    /// Caches a user-attached PDF for the given window/document source key so subsequent scans in it reuse the PDF silently.
    public func attach(_ paper: Paper, for sourceKey: String?, fileURL: URL? = nil) {
        guard let sourceKey, !sourceKey.isEmpty else { return }
        attachedPapers[sourceKey] = paper
        attachedOrder.removeAll { $0 == sourceKey }
        attachedOrder.insert(sourceKey, at: 0)
        while attachedOrder.count > 10 {
            let evicted = attachedOrder.removeLast()
            attachedPapers.removeValue(forKey: evicted)
        }
        // A window known only by its number is another window after a restart, so that isn't written down.
        if let fileURL, !Self.isWindowNumberKey(sourceKey) {
            attachedStore.save(url: fileURL, for: sourceKey)
        }
    }

    /// Forgets the PDF attached to this window or document.
    public func detach(_ sourceKey: String?) {
        guard let sourceKey, !sourceKey.isEmpty else { return }
        attachedPapers.removeValue(forKey: sourceKey)
        attachedOrder.removeAll { $0 == sourceKey }
        attachedStore.remove(for: sourceKey)
    }

    static func isWindowNumberKey(_ key: String) -> Bool {
        let parts = key.split(separator: "|", omittingEmptySubsequences: false)
        return parts.count == 2 && !key.contains("://") && !parts[1].isEmpty && parts[1].allSatisfy(\.isNumber)
    }

    /// What Paper Memory files a document under when only its text was read. Empty when nothing tells the document from
    /// others, so that nothing is remembered. An address or a title may still stand for several documents, so this only says where to
    /// look: `GlossaryStore.entries(usableWith:)` decides what is used.
    static func memoryKey(address: URL?, app: String, windowTitle: String?) -> String {
        if let address {
            if address.isFileURL { return address.standardizedFileURL.path }
            var parts = URLComponents(url: address, resolvingAgainstBaseURL: false)
            if let fragment = parts?.fragment, isPlace(fragment) { parts?.fragment = nil }
            return parts?.string ?? address.absoluteString
        }
        guard let title = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title != app,
              !title.lowercased().hasPrefix("untitled") else { return "" }
        return "\(app)|\(title)"
    }

    /// Whether the end of an address, after its #, reads like a place in the document, such as a section or a page. Anything else, as in
    /// "#/document/A", may be what tells the documents of a site apart.
    private static func isPlace(_ fragment: String) -> Bool {
        fragment.hasPrefix(":~:") || fragment.range(of: #"^(page=\d+|[\w.:-]*)$"#, options: .regularExpression) != nil
    }

    /// Resolves a previously attached PDF from memory or disk store.
    public func attachedPaper(for sourceKey: String) -> Paper? {
        if let cached = attachedPapers[sourceKey] { return cached }
        guard let url = attachedStore.url(for: sourceKey), let paper = Paper(file: url) else { return nil }
        attach(paper, for: sourceKey, fileURL: nil)
        return paper
    }

    public func paper(in window: WindowInfo?) async -> Found {
        guard let window else {
            return Found(status: .selectionOnly(reason: "No window was found under the selection, so there is no paper."))
        }
        let asked = await askForPages(of: window)
        let found = await document(in: window)
        if asked { stopAsking(window.pid) }
        return found
    }

    /// Firefox, and browsers made from it, describe their pages only while an app says that it reads them. This is said for as long as
    /// the paper is looked for. Where it holds already, as with VoiceOver, it is left alone. Returns whether it has to be taken back.
    private func askForPages(of window: WindowInfo) async -> Bool {
        guard !window.app.hasPrefix("Zotero"), Accessible.isMadeFromFirefox(NSRunningApplication(processIdentifier: window.pid)?.executableURL) else { return false }
        let app = Accessible(element: AXUIElementCreateApplication(window.pid))
        if describing[window.pid] == nil {
            guard !app.describesPages else { return false }
            app.describePages(true)
        }
        describing[window.pid, default: 0] += 1
        // It takes a moment the first time.
        for _ in 0..<20 where Accessible.window(window)?.anyWebURL == nil { try? await Task.sleep(for: .milliseconds(100)) }
        return true
    }

    private func stopAsking(_ pid: pid_t) {
        guard let count = describing[pid] else { return }
        describing[pid] = count > 1 ? count - 1 : nil
        if count == 1 { Accessible(element: AXUIElementCreateApplication(pid)).describePages(false) }
    }

    private func document(in window: WindowInfo) async -> Found {
        let element = Accessible.window(window)
        let windowTitle = element?.title
        let safariPDF = element?.safariPDF
        let address = element?.address ?? (safariPDF == nil ? nil : element?.safariAddress) ?? element?.webArea?.url ?? element?.anyWebURL
        let sourceKey = address?.absoluteString
            ?? (windowTitle.flatMap { $0.isEmpty ? nil : "\(window.app)|\($0)" } ?? "\(window.app)|\(window.id)")

        if let attached = attachedPaper(for: sourceKey) {
            return Found(paper: attached, status: .attachedPDF, sourceKey: sourceKey)
        }

        // Newer versions of macOS can allow this for some apps only, so being untrusted in general doesn't settle it.
        guard element != nil || AXIsProcessTrusted() else {
            return Found(
                status: .selectionOnly(reason: "Quod needs Accessibility permission to read \(window.app)'s document."),
                sourceKey: sourceKey
            )
        }

        if let address, address.isFileURL {
            let changed = (try? address.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let key = "\(address.standardizedFileURL.path)|\(changed?.timeIntervalSince1970 ?? 0)"
            if let paper = keep(key, { Paper(file: address) }) {
                return Found(paper: paper, status: .fullPDF, sourceKey: sourceKey)
            }
            if let paper = keep(key, { Self.textFile(address) }) {
                return Found(paper: paper, status: .textFile, sourceKey: sourceKey)
            }
        }

        let onWeb = address.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        var triedWebPDF = false
        if let onWeb {
            let derived = Self.academicPDFURL(from: onWeb)
            let pdfURL: URL? = (safariPDF != nil || Self.looksLikePDF(onWeb) || (element?.showsChromePDF == true)) ? onWeb : derived
            if let pdfURL {
                triedWebPDF = true
                if let paper = await fetched(pdfURL) {
                    return Found(paper: paper, status: .fullPDF, sourceKey: sourceKey)
                }
            }
        }

        let inZotero = window.app.hasPrefix("Zotero")
        if inZotero, let windowTitle, let file = zotero.document(windowTitle: windowTitle), let paper = kept(file: file) {
            return Found(paper: paper, status: .fullPDF, sourceKey: sourceKey)
        }

        if onWeb == nil, let paper = await openPDF(pid: window.pid, windowTitle: windowTitle) {
            return Found(paper: paper, status: .fullPDF, sourceKey: sourceKey)
        }

        if let element, let paper = await readText(of: element, title: onWeb?.host() ?? windowTitle ?? window.app,
                                                  key: Self.memoryKey(address: address, app: window.app, windowTitle: windowTitle)) {
            let reason = triedWebPDF
                ? "The PDF from \(onWeb?.host() ?? window.app) could not be fetched (it may require a sign-in). Only scraped text was read, without page images."
                : "Only text could be read from \(window.app), without page images — equations on other pages may be misread."
            return Found(paper: paper, status: .textOnly(reason: reason), sourceKey: sourceKey)
        }

        let reason = triedWebPDF
            ? "The PDF from \(onWeb?.host() ?? window.app) could not be fetched (it may require a sign-in) and no text was available."
            : inZotero ? "The PDF shown was not found in Zotero's library."
            : "\(window.app) does not expose which document it shows."
        return Found(status: .selectionOnly(reason: reason), sourceKey: sourceKey)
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
        return Paper(title: url.lastPathComponent, pages: [text], key: url.standardizedFileURL.path)
    }

    static func looksLikePDF(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.hasSuffix(".pdf") || path.contains("/pdf/") || path.hasSuffix("/pdf")
    }

    /// Converts arXiv `/html/<id>` or `/abs/<id>` URLs into their direct PDF URL.
    static func arxivPDFURL(from url: URL) -> URL? {
        guard let host = url.host()?.lowercased(),
              host == "arxiv.org" || host == "www.arxiv.org" || host == "export.arxiv.org" else { return nil }
        let path = url.path
        for prefix in ["/html/", "/abs/"] where path.hasPrefix(prefix) {
            var id = String(path.dropFirst(prefix.count))
            while id.hasSuffix("/") { id.removeLast() }
            if id.hasSuffix(".html") { id.removeLast(5) }
            guard !id.isEmpty else { return nil }
            return URL(string: "https://arxiv.org/pdf/\(id)")
        }
        return nil
    }

    /// Converts common academic paper landing / HTML-reader URLs into their direct PDF URL.
    public static func academicPDFURL(from url: URL) -> URL? {
        guard let host = url.host()?.lowercased() else { return nil }
        if let arxiv = arxivPDFURL(from: url) { return arxiv }

        let path = url.path
        func trimmedID(after prefix: String, stripping suffix: String? = ".html") -> String? {
            guard path.hasPrefix(prefix) else { return nil }
            var id = String(path.dropFirst(prefix.count))
            while id.hasSuffix("/") { id.removeLast() }
            if let suffix, id.hasSuffix(suffix) { id.removeLast(suffix.count) }
            return id.isEmpty ? nil : id
        }

        switch host {
        case "ar5iv.labs.arxiv.org", "ar5iv.org":
            if let id = trimmedID(after: "/html/") ?? trimmedID(after: "/abs/") {
                return URL(string: "https://arxiv.org/pdf/\(id)")
            }
        case "alphaxiv.org", "www.alphaxiv.org":
            if let id = trimmedID(after: "/abs/") ?? trimmedID(after: "/overview/") {
                return URL(string: "https://arxiv.org/pdf/\(id)")
            }
        case "huggingface.co", "www.huggingface.co":
            if let id = trimmedID(after: "/papers/", stripping: nil),
               id.range(of: #"^\d{4}\.\d{4,5}(v\d+)?$"#, options: .regularExpression) != nil {
                return URL(string: "https://arxiv.org/pdf/\(id)")
            }
        case "openreview.net", "www.openreview.net":
            if path == "/forum" || path == "/forum/",
               let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let id = components.queryItems?.first(where: { $0.name == "id" })?.value,
               !id.isEmpty {
                var out = URLComponents(string: "https://openreview.net/pdf")!
                out.queryItems = [URLQueryItem(name: "id", value: id)]
                return out.url
            }
        case "biorxiv.org", "www.biorxiv.org", "medrxiv.org", "www.medrxiv.org":
            if path.hasPrefix("/content/") {
                var rest = String(path.dropFirst("/content/".count))
                while rest.hasSuffix("/") { rest.removeLast() }
                for suffix in [".full.pdf", ".abstract", ".full", ".pdf"] where rest.hasSuffix(suffix) {
                    rest.removeLast(suffix.count)
                    break
                }
                guard !rest.isEmpty else { return nil }
                return URL(string: "https://\(host)/content/\(rest).full.pdf")
            }
        case "aclanthology.org", "www.aclanthology.org":
            let reserved: Set<String> = ["venues", "events", "people", "volumes", "sigs", "faq", "info", "search"]
            let segments = path.split(separator: "/").map(String.init)
            if segments.count == 1 {
                let raw = segments[0]
                let id = raw.hasSuffix(".pdf") ? String(raw.dropLast(4)) : raw
                if !id.isEmpty, !reserved.contains(id.lowercased()) {
                    return URL(string: "https://aclanthology.org/\(id).pdf")
                }
            }
        case "proceedings.mlr.press":
            let segments = path.split(separator: "/").map(String.init)
            if segments.count == 2, segments[1].hasSuffix(".html") {
                let vol = segments[0]
                let id = String(segments[1].dropLast(5))
                if !vol.isEmpty, !id.isEmpty {
                    return URL(string: "https://proceedings.mlr.press/\(vol)/\(id)/\(id).pdf")
                }
            }
        case "proceedings.neurips.cc", "papers.nips.cc":
            if path.contains("/hash/"), path.hasSuffix(".html"),
               let updatedRange = path.range(of: #"-Abstract(.*)\.html$"#, options: .regularExpression) {
                let matched = String(path[updatedRange])
                let suffix = matched.dropFirst("-Abstract".count).dropLast(".html".count)
                let newPath = path
                    .replacingOccurrences(of: "/hash/", with: "/file/")
                    .replacingCharacters(in: updatedRange, with: "-Paper\(suffix).pdf")
                var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                components?.path = newPath
                components?.query = nil
                components?.fragment = nil
                return components?.url
            }
        default:
            break
        }
        return nil
    }

    /// Silent open-file fallback using `lsof` for PDF viewers that don't expose `kAXDocumentAttribute`.
    private func openPDF(pid: pid_t, windowTitle: String?) async -> Paper? {
        let executable = "/usr/sbin/lsof"
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        guard let output = try? await Subprocess.run(
            executable,
            ["-Fn", "-p", String(pid)],
            environment: Subprocess.environment(),
            directory: FileManager.default.temporaryDirectory,
            timeout: 2
        ), !output.timedOut, output.status == 0 else { return nil }
        let paths = String(decoding: output.out, as: UTF8.self)
            .split(separator: "\n")
            .compactMap { line -> String? in
                guard line.hasPrefix("n/") else { return nil }
                return String(line.dropFirst())
            }
        guard let url = Self.matchOpenPDF(paths: paths, windowTitle: windowTitle) else { return nil }
        return kept(file: url)
    }

    private func kept(file url: URL) -> Paper? {
        let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return keep("\(url.standardizedFileURL.path)|\(changed?.timeIntervalSince1970 ?? 0)") { Paper(file: url) }
    }

    /// The open PDF that the window names, by its file name or by the title written in it. A program keeps files open that it
    /// does not show, so a PDF the window doesn't name is left alone, even when it is the only one. So are two different files that it
    /// names equally well, such as two called main.pdf.
    static func matchOpenPDF(paths: [String], windowTitle: String?,
                             fileExists: (String) -> Bool = { FileManager.default.isReadableFile(atPath: $0) },
                             documentTitle: (URL) -> String? = { PDFDocument(url: $0)?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String }) -> URL? {
        let excludedPrefixes = ["/System/", "/Applications/", "/usr/", "/private/var/"]
        let home = NSHomeDirectory()
        let userCachesPrefix = home + "/Library/Caches/"
        let userLibraryPrefix = home + "/Library/"
        let mobileDocsPrefix = home + "/Library/Mobile Documents/"

        guard let title = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !title.isEmpty else { return nil }
        var seen = Set<String>()
        var candidates: [URL] = []
        for path in paths {
            guard path.lowercased().hasSuffix(".pdf"), seen.insert(path).inserted else { continue }
            if excludedPrefixes.contains(where: { path.hasPrefix($0) }) { continue }
            if path.hasPrefix("/Library/") { continue }
            if path.hasPrefix(userCachesPrefix) { continue }
            if path.hasPrefix(userLibraryPrefix) && !path.hasPrefix(mobileDocsPrefix) { continue }
            guard fileExists(path) else { continue }
            candidates.append(URL(fileURLWithPath: path))
        }

        func named(_ name: String) -> Bool { stands(name, in: title) }
        func longest(_ score: (URL) -> Int) -> [URL] {
            let scored = candidates.map { ($0, score($0)) }.filter { $0.1 > 0 }
            let most = scored.map(\.1).max()
            return scored.filter { $0.1 == most }.map(\.0)
        }
        var best = longest { url in
            let filename = url.lastPathComponent.lowercased()
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            if filename.count >= 4, named(filename) { return filename.count }
            return stem.count >= 4 && named(stem) ? stem.count : 0
        }
        if best.isEmpty {
            best = longest { url in
                let written = documentTitle(url)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                return written.count >= 8 && named(written) ? written.count : 0
            }
        }
        // One file may be open under two paths.
        return Set(best.map { $0.resolvingSymlinksInPath().path }).count == 1 ? best.first : nil
    }

    /// Whether the name stands in the title by itself, so that "main" isn't found in "Domain walls".
    static func stands(_ name: String, in title: String) -> Bool {
        var from = title.startIndex
        while let found = title.range(of: name, range: from..<title.endIndex) {
            let before = found.lowerBound > title.startIndex ? title[title.index(before: found.lowerBound)] : " "
            let after = found.upperBound < title.endIndex ? title[found.upperBound] : " "
            if !before.isLetter, !before.isNumber, !after.isLetter, !after.isNumber { return true }
            from = title.index(after: found.lowerBound)
        }
        return false
    }

    /// The PDF at an address the browser already shows, kept in memory only.
    private func fetched(_ url: URL) async -> Paper? {
        if let paper = kept.first(where: { $0.key == url.absoluteString })?.paper { return paper }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 40
        var request = URLRequest(url: url)
        request.setValue("application/pdf,*/*", forHTTPHeaderField: "Accept")
        request.setValue("Quod/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession(configuration: configuration).data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let name = response.suggestedFilename ?? url.lastPathComponent
        return keep(url.absoluteString) { Paper(data: data, title: name, key: url.absoluteString) }
    }

    private func readText(of element: Accessible, title: String, key: String) async -> Paper? {
        // A browser starts to describe a page only once it is asked, so the first answer may be empty.
        for attempt in 0..<4 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(500)) }
            let pages = (element.safariPDF ?? element.webArea ?? element).pages()
            if pages.reduce(0, { $0 + $1.count }) > 400 { return Paper(title: title, pages: pages, key: key) }
        }
        return nil
    }
}

/// A thin cover over the accessibility calls Quod needs.
struct Accessible {
    let element: AXUIElement

    private static let describes = "AXEnhancedUserInterface"
    var describesPages: Bool { value(Self.describes) as? Bool == true }
    /// Firefox does this but answers that it can not, so the answer is not looked at.
    func describePages(_ wanted: Bool) { AXUIElementSetAttributeValue(element, Self.describes as CFString, wanted as CFBoolean) }

    /// Whether the app contains Firefox's engine, as Firefox itself, Zen and LibreWolf do.
    static func isMadeFromFirefox(_ program: URL?) -> Bool {
        program.map { FileManager.default.fileExists(atPath: $0.deletingLastPathComponent().appending(path: "XUL").path) } ?? false
    }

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
    var title: String? { string(kAXTitleAttribute) }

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

    /// Any web area with an HTTP(S) or file URL (skips chrome-extension wrappers such as built-in PDF viewers).
    var anyWebURL: URL? {
        search(limit: 1500) { item in
            guard item.role == "AXWebArea", let scheme = item.url?.scheme?.lowercased() else { return false }
            return scheme == "http" || scheme == "https" || scheme == "file"
        }?.url
    }

    /// Safari's own PDF viewer, when it fills the window. Safari then names no document and has no web page in its tree.
    /// A PDF inside a web page doesn't count, as the window's address is that page's.
    var safariPDF: Accessible? {
        guard string(kAXIdentifierAttribute)?.hasPrefix("SafariWindow") == true,
              let shown = search(limit: 1500, { $0.role == "AXWebArea" || $0.string(kAXSubroleAttribute) == "AXPDFPluginSubrole" }),
              shown.role != "AXWebArea" else { return nil }
        return shown
    }

    /// What Safari's address field holds. That is the whole address, even while the field shows only the site's name.
    var safariAddress: URL? {
        search(limit: 1500) { $0.string(kAXIdentifierAttribute) == "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD" }?
            .string(kAXValueAttribute).flatMap(Self.fullAddress)
    }

    /// The address in `text`, unless it is a search or a half-typed address.
    static func fullAddress(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "file" { return url.path.count > 1 ? url : nil }
        return ["http", "https"].contains(scheme) && url.host()?.isEmpty == false ? url : nil
    }

    /// Whether an element with this role and these names is a page of a PDF: Safari gives pages a role, Chrome a name.
    static func isPage(role: String?, names: [String?]) -> Bool {
        role == "AXPage" || names.contains { $0?.range(of: #"^Page \d+$"#, options: .regularExpression) != nil }
    }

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
            if Self.isPage(role: values[0] as? String, names: [values[2] as? String, values[3] as? String]), !pages[pages.count - 1].isEmpty { pages.append([]) }
            for child in values[4] as? [AXUIElement] ?? [] { visit(child, depth: depth + 1) }
        }
        visit(element, depth: 0)
        return pages.map { $0.joined(separator: "\n") }.filter { !$0.isEmpty }
    }
}
