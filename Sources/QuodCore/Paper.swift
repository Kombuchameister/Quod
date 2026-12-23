import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Vision

/// The document a selection was made in: its text page by page and, where the file could be read, its pages as pictures.
public final class Paper: @unchecked Sendable {
    public let title: String
    /// Each page's text. Maths in it is usually scrambled; prose is reliable.
    public let pages: [String]
    private let document: PDFDocument?
    private let lock = NSLock()
    /// The pages with letters and digits only, for looking quotes up.
    private lazy var plain = pages.map(Self.plain)

    public init(title: String, pages: [String], document: PDFDocument? = nil) {
        (self.title, self.pages, self.document) = (title, pages, document)
    }

    /// nil when the data is no PDF, or a locked one.
    public convenience init?(data: Data, title: String) {
        guard data.prefix(1024).range(of: Data("%PDF".utf8)) != nil, let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else { return nil }
        self.init(title: title, pages: (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }, document: document)
    }

    public convenience init?(file: URL) {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        self.init(data: data, title: file.lastPathComponent)
    }

    public var hasPictures: Bool { document != nil }

    /// A page, counted from 1, as a JPEG drawn from the file, whatever is on screen.
    public func picture(ofPage number: Int, dpi: CGFloat = 130) -> Data? {
        lock.withLock {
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
            return context.makeImage().flatMap { Pictures.jpeg($0) }
        }
    }

    /// The page the user is looking at, counted from 1, found by the words read on screen. Rare words count for more.
    public func page(showing selection: String, window: String) -> Int? {
        let words = pages.map { Set(Self.tokens($0)) }
        var spread: [String: Int] = [:]
        for page in words { for word in page { spread[word, default: 0] += 1 } }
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

    /// The page, counted from 1, on which `quote` stands; `hint` is looked at first. Spacing, case, punctuation and line breaks
    /// don't matter. A longer quote may have a few words read differently, as text around maths often is.
    public func page(quoting quote: String, hint: Int?) -> Int? {
        let wanted = Self.plain(quote)
        guard wanted.count >= 4 else { return nil }
        var order = Array(plain.indices)
        if let hint, order.contains(hint - 1) { order.removeAll { $0 == hint - 1 }; order.insert(hint - 1, at: 0) }
        if let found = order.first(where: { plain[$0].contains(wanted) }) { return found + 1 }
        let words = Self.words(quote)
        guard words.count >= 5 else { return nil }
        for index in order {
            let page = Self.words(pages[index])
            let length = words.count + 3
            guard page.count >= words.count else { continue }
            let target = Set(words)
            for start in stride(from: 0, through: max(0, page.count - length), by: 1) {
                let window = Set(page[start..<min(start + length, page.count)])
                if Double(target.intersection(window).count) >= 0.85 * Double(target.count) { return index + 1 }
            }
        }
        return nil
    }

    static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    static func words(_ text: String) -> [String] {
        text.precomposedStringWithCompatibilityMapping.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 3 }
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
    public static func text(in image: CGImage, carefully: Bool) async -> String {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = carefully ? .accurate : .fast
            request.usesLanguageCorrection = false
            do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { NSLog("Quod: text recognition failed: %@", error.localizedDescription) }
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }.value
    }
}
