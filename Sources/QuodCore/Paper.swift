import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Vision

/// How Quod obtained the document behind a selection. Degraded or missing context is surfaced loudly in the UI.
public enum ContextStatus: Sendable, Hashable, Codable {
    case fullPDF
    case textFile
    case textOnly(reason: String)
    case selectionOnly(reason: String)
    case attachedPDF

    public var isDegradedOrMissing: Bool {
        switch self {
        case .textOnly, .selectionOnly: true
        case .fullPDF, .textFile, .attachedPDF: false
        }
    }

    /// The same, saying at its end what the model got in the paper's place.
    func saying(windowWasSent: Bool) -> ContextStatus {
        guard case .selectionOnly(let reason) = self else { return self }
        return .selectionOnly(reason: reason + (windowWasSent ? " The selection and a picture of its window were sent instead." : " Only the selection was sent."))
    }
}

/// The document a selection was made in: its text page by page and, where the file could be read, its pages as pictures.
public final class Paper: @unchecked Sendable {
    public let title: String
    /// Stable key identifying the paper (standardized file path, web URL, or fallback title).
    public let key: String
    /// Each page's text. Maths in it is usually scrambled; prose is reliable.
    public let pages: [String]
    private let document: PDFDocument?
    private let lock = NSLock()
    private var pagePictureCache: [String: Data] = [:]
    private var pagePictureOrder: [String] = []
    private let maxCachedPagePictures = 24
    /// The pages as quotes are looked up in them, each worked out when it is first needed.
    private var quotedPages: [Int: QuotedText] = [:]
    /// The words and numbers of each page, and on how many pages each stands.
    private var index: (pages: [Set<String>], spread: [String: Int])?
    private let textLock = NSLock()

    public init(title: String, pages: [String], document: PDFDocument? = nil, key: String? = nil) {
        (self.title, self.key, self.pages, self.document) = (title, key ?? title, pages, document)
    }

    /// nil when the data is no PDF, or a locked one.
    public convenience init?(data: Data, title: String, key: String? = nil) {
        guard data.prefix(1024).range(of: Data("%PDF".utf8)) != nil, let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else { return nil }
        self.init(title: title, pages: (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }, document: document, key: key)
    }

    public convenience init?(file: URL) {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        self.init(data: data, title: file.lastPathComponent, key: file.standardizedFileURL.path)
    }

    public var hasPictures: Bool { document != nil }

    /// Whether `key` stands for this document alone, as the path of a file or the address of a PDF does. Where only text was read from a
    /// window, the key is the address of a page or the title of the window, and either may show another document the next time.
    var isIdentified: Bool { document != nil || key.hasPrefix("/") }

    /// A page, counted from 1, as a JPEG drawn from the file, whatever is on screen.
    public func picture(ofPage number: Int, dpi: CGFloat = 130) -> Data? {
        let cacheKey = "\(number)@\(Int(dpi.rounded()))"
        return lock.withLock {
            if let cached = pagePictureCache[cacheKey] {
                pagePictureOrder.removeAll { $0 == cacheKey }
                pagePictureOrder.append(cacheKey)
                return cached
            }
            guard let page = document?.page(at: number - 1) else { return nil }
            let bounds = page.bounds(for: .cropBox)
            let turned = page.rotation % 180 != 0
            let size = turned ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
            let scale = min(dpi / 72, 2200 / max(size.width, size.height))
            guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: context)
            guard let data = context.makeImage().flatMap({ Pictures.jpeg($0) }) else { return nil }
            pagePictureCache[cacheKey] = data
            pagePictureOrder.append(cacheKey)
            while pagePictureOrder.count > maxCachedPagePictures {
                let oldest = pagePictureOrder.removeFirst()
                pagePictureCache.removeValue(forKey: oldest)
            }
            return data
        }
    }

    /// Renders a page (1-indexed) as an `NSImage`, optionally highlighting `quote` matches in translucent yellow.
    public func previewImage(ofPage number: Int, highlighting quote: String?, dpi: CGFloat = 140) -> NSImage? {
        lock.withLock {
            guard let document, let page = document.page(at: number - 1) else { return nil }
            let bounds = page.bounds(for: .cropBox)
            let turned = page.rotation % 180 != 0
            let size = turned ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
            let scale = min(dpi / 72, 1800 / max(size.width, size.height))
            let width = max(1, Int(size.width * scale))
            let height = max(1, Int(size.height * scale))
            guard let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return nil }

            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.saveGState()
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: context)

            if let quote = quote?.trimmingCharacters(in: .whitespacesAndNewlines), quote.count >= 4 {
                let candidates = Self.highlightCandidates(for: quote)
                var highlightRects: [CGRect] = []
                for needle in candidates {
                    let matches = document.findString(needle, withOptions: .caseInsensitive)
                    let onPage = matches.filter { selection in
                        selection.pages.contains { document.index(for: $0) == number - 1 }
                    }
                    if !onPage.isEmpty {
                        for selection in onPage {
                            let rect = selection.bounds(for: page)
                            if !rect.isNull && !rect.isEmpty {
                                highlightRects.append(rect)
                            }
                        }
                        break
                    }
                }
                if !highlightRects.isEmpty {
                    let transform = page.transform(for: .cropBox)
                    context.concatenate(transform)
                    context.setFillColor(NSColor.systemYellow.withAlphaComponent(0.38).cgColor)
                    for rect in highlightRects {
                        context.fill(rect.insetBy(dx: -2, dy: -1))
                    }
                }
            }

            context.restoreGState()
            guard let cgImage = context.makeImage() else { return nil }
            return NSImage(cgImage: cgImage, size: NSSize(width: size.width, height: size.height))
        }
    }

    private static func highlightCandidates(for quote: String) -> [String] {
        let collapsed = quote
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        var results: [String] = [collapsed]
        let tokens = collapsed.split(separator: " ").map(String.init)
        for windowSize in [6, 5, 4, 3] where tokens.count >= windowSize {
            results.append(tokens.prefix(windowSize).joined(separator: " "))
            if tokens.count > windowSize {
                let mid = (tokens.count - windowSize) / 2
                results.append(tokens[mid..<(mid + windowSize)].joined(separator: " "))
            }
        }
        return results
    }

    /// The page the user is looking at, counted from 1, found by the words read on screen. Rare words count for more.
    public func page(showing selection: String, window: String) -> Int? {
        let (words, spread) = textLock.withLock {
            if let index { return index }
            let words = pages.map { Set(Self.tokens($0)) }
            var spread: [String: Int] = [:]
            for page in words { for word in page { spread[word, default: 0] += 1 } }
            index = (words, spread)
            return (words, spread)
        }
        let (chosen, around) = (Set(Self.tokens(selection)), Set(Self.tokens(window)))
        // Only words the paper has count: the window's own buttons and misread maths say nothing.
        let known = chosen.union(around).filter { spread[$0] != nil }
        guard known.count >= 3 else { return nil }
        let scores = words.map { page in
            known.intersection(page).reduce(0.0) { $0 + (chosen.contains($1) ? 2 : 1) / Double(spread[$1] ?? 1) }
        }
        guard let best = scores.max(), let index = scores.firstIndex(of: best),
              Double(known.intersection(words[index]).count) >= 0.5 * Double(known.count) else { return nil }
        return index + 1
    }

    /// Words and numbers, so that an equation's number counts too.
    static func tokens(_ text: String) -> [String] {
        text.precomposedStringWithCompatibilityMapping.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 || $0.allSatisfy(\.isNumber) }
    }

    /// The page, counted from 1, on which `quote` stands; `hint` is looked at first. Spacing, punctuation, line breaks and the case
    /// of words don't matter, and a longer quote may have a few words read differently, as text around maths often is. A place that has
    /// the same words but another sign, number, symbol or a "not" is no such page. X and x are two symbols.
    public func page(quoting quote: String, hint: Int?) -> Int? {
        let wanted = QuotedText(quote)
        guard wanted.plain.count >= 4 else { return nil }
        var order = Array(pages.indices)
        if let hint, order.contains(hint - 1) { order.removeAll { $0 == hint - 1 }; order.insert(hint - 1, at: 0) }
        return (order.first { quoted(onPage: $0).states(wanted) } ?? order.first { quoted(onPage: $0).nearlyStates(wanted) }).map { $0 + 1 }
    }

    /// Whether text that was copied somewhere stands on one of these pages, letter by letter. A short formula stands in many papers,
    /// so finding one says nothing.
    public func holds(_ copied: String) -> Bool {
        guard copied.utf8.count <= 20_000 else { return false }
        let wanted = QuotedText(copied)
        return wanted.plain.count >= 20 && pages.indices.contains { quoted(onPage: $0).states(wanted) }
    }

    /// Whether some stretch of `length` words holds nearly all of `target`.
    static func stands(_ target: Set<String>, in page: [String], within length: Int) -> Bool { !spans(of: target, in: page, within: length).isEmpty }

    /// Every stretch of `length` words that holds nearly all of `target`. Those that overlap come as one.
    static func spans(of target: Set<String>, in page: [String], within length: Int) -> [Range<Int>] {
        var counts: [String: Int] = [:], found: [Range<Int>] = []
        for (index, word) in page.enumerated() {
            if index >= length, let count = counts[page[index - length]] { counts[page[index - length]] = count > 1 ? count - 1 : nil }
            if target.contains(word) { counts[word, default: 0] += 1 }
            guard Double(counts.count) >= 0.85 * Double(target.count) else { continue }
            let span = max(0, index + 1 - length)..<index + 1
            if let last = found.last, last.upperBound > span.lowerBound { found[found.count - 1] = last.lowerBound..<span.upperBound } else { found.append(span) }
        }
        return found
    }

    private func quoted(onPage index: Int) -> QuotedText {
        textLock.withLock {
            if let kept = quotedPages[index] { return kept }
            let made = QuotedText(pages[index])
            quotedPages[index] = made
            return made
        }
    }

    /// The text to send, with page marks. A long document is cut to its opening and the pages around the selection, and says so.
    func excerpt(around page: Int?, limit: Int = 220_000) -> (text: String, sent: [Int]) {
        var chosen = Array(pages.indices)
        if pages.reduce(0, { $0 + $1.count }) > limit {
            let centre = (page ?? 1) - 1
            let order = Array(pages.indices.prefix(4)) + pages.indices.sorted { abs($0 - centre) < abs($1 - centre) }
            var total = 0, kept = Set<Int>()
            for index in order where !kept.contains(index) {
                total += pages[index].count
                if total > limit { break }
                kept.insert(index)
            }
            chosen = kept.sorted()
        }
        return (chosen.map { "=== Page \($0 + 1) ===\n\(pages[$0])" }.joined(separator: "\n\n"), chosen.map { $0 + 1 })
    }
}

public enum Pictures {
    public static func jpeg(_ image: CGImage, quality: CGFloat = 0.85) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    public static func png(_ image: CGImage) -> Data? { NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) }

    public static func cgImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// The words in a picture, read on this Mac. The quick way is enough to tell pages apart. The careful one reads better, but macOS
    /// takes about half a minute to set it up the first time.
    ///
    /// Not in a `Task`: Vision blocks its thread and needs one of Swift's own to finish. On a Mac with few cores, two pictures at once
    /// took all of those, and Vision waited for itself forever.
    public static func text(in image: CGImage, carefully: Bool) async -> String {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = carefully ? .accurate : .fast
                request.usesLanguageCorrection = false
                do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { NSLog("Quod: text recognition failed: %@", error.localizedDescription) }
                done.resume(returning: (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n"))
            }
        }
    }
}
