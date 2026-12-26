import PDFKit
import XCTest
@testable import Quod
@testable import QuodCore

/// What was remembered from one document is neither sent with another nor taken as given there. No model is asked.
final class PaperMemoryTests: XCTestCase {
    private var folder: URL!
    private var store: GlossaryStore { GlossaryStore(fileURL: folder.appending(path: "glossary.json")) }
    private let secret = "The private marker of document A is that x > 0 holds", short = "with m > 0"
    private let filler = String(repeating: "A different example is worked out here. ", count: 30)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "quod-memory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func domain(_ code: String, _ quote: String, _ grounding: Grounding) -> ContextItem {
        ContextItem(id: code, kind: .domain, latex: code, wolfram: code, quote: quote, grounding: grounding)
    }

    /// What goes out with `paper`, and whether the assumption that the user confirmed earlier under the same key counts as confirmed.
    private func used(with paper: Paper, forPlot: Bool = false) async throws -> (sent: String, isConfirmed: Bool) {
        store.record(items: [domain("x > 0", secret, .paper(page: 1)), domain("m > 0", short, .paper(page: 1)), domain("y > 0", "", .user)], for: paper.key, paperTitle: "A")
        var engine = Engine(provider: .gemini, effort: "", glossary: store)
        engine.client.standIn = { _ in (.object([:]), "stand-in") }
        let reading = try await engine.read(Selection(clipboardText: "t = 1", paper: paper), system: "", schema: .object([:]), task: "", forCheck: !forPlot, progress: { _ in })
        var context = [domain("y > 0", "", .notFound)]
        Engine.applyUserGlossary(&context, from: engine.remembered(for: paper))
        return (reading.question.supplemental, context[0].grounding == .user)
    }

    /// The address of a page and the title of a window can stand for several documents, so what is in the document decides.
    func testWhereOnlyTextWasReadNothingFromAnotherDocumentIsUsed() async throws {
        let address = URL(string: "https://example.org/reader#documentB")
        for key in [PaperFinder.memoryKey(address: address, app: "Browser", windowTitle: "B"), PaperFinder.memoryKey(address: nil, app: "Reader", windowTitle: "main")] {
            for forPlot in [false, true] {
                let other = try await used(with: Paper(title: "B", pages: [filler + short], key: key), forPlot: forPlot)
                XCTAssertFalse(other.sent.contains("private marker") || other.sent.contains("y > 0"), other.sent)
                XCTAssertFalse(other.sent.contains("m > 0"), "A short quote stands in many papers")
                XCTAssertFalse(other.isConfirmed)
                let same = try await used(with: Paper(title: "A", pages: [filler + secret + ", " + short], key: key), forPlot: forPlot)
                XCTAssertTrue(same.sent.contains(secret), same.sent)
                XCTAssertFalse(same.sent.contains("y > 0"), "Nothing shows that this was confirmed for this document")
                XCTAssertFalse(same.isConfirmed)
            }
        }
    }

    /// A file is known by its path. A quote that it no longer holds is left out all the same.
    func testInAFileWhatTheUserConfirmedIsUsedAgain() async throws {
        let before = try await used(with: Paper(title: "a.tex", pages: [filler + secret + ", " + short], key: "/papers/a.tex"))
        XCTAssertTrue(before.sent.contains(secret) && before.sent.contains(short) && before.sent.contains("(user confirmed)"), before.sent)
        XCTAssertTrue(before.isConfirmed)
        let after = try await used(with: Paper(title: "a.tex", pages: [filler + secret.replacingOccurrences(of: "x", with: "X")], key: "/papers/a.tex"))
        XCTAssertFalse(after.sent.contains("private marker") || after.sent.contains(short), after.sent)
        XCTAssertTrue(after.isConfirmed)
    }

    /// The address of a PDF that was fetched stands for that PDF.
    func testAFetchedPDFIsKnownByItsAddress() async throws {
        let picture = NSImage(size: NSSize(width: 40, height: 40), flipped: false) { NSColor.white.setFill(); $0.fill(); return true }
        let document = PDFDocument()
        document.insert(try XCTUnwrap(PDFPage(image: picture)), at: 0)
        let paper = try XCTUnwrap(Paper(data: try XCTUnwrap(document.dataRepresentation()), title: "a.pdf", key: "https://example.org/a.pdf"))
        let isConfirmed = try await used(with: paper).isConfirmed
        XCTAssertTrue(isConfirmed)
    }

    /// A result opened again from History has no paper at hand.
    func testAResultWithoutItsPaperNeedsTheKeyOfAFileOrPDF() {
        let engine = Engine(provider: .gemini, effort: "", glossary: store)
        for key in ["/papers/a.pdf", "https://example.org/a"] { store.record(items: [domain("y > 0", "", .user)], for: key, paperTitle: "A") }
        XCTAssertEqual(engine.remembered(for: nil, or: "/papers/a.pdf").count, 1)
        XCTAssertEqual(engine.remembered(for: nil, or: "https://example.org/a", status: .fullPDF).count, 1)
        XCTAssertTrue(engine.remembered(for: nil, or: "https://example.org/a", status: .textOnly(reason: "")).isEmpty)
        XCTAssertTrue(engine.remembered(for: nil, or: "https://example.org/a").isEmpty)
        XCTAssertTrue(engine.remembered(for: nil).isEmpty)
    }

    @MainActor
    func testTheNoticeNamesWhatIsRemembered() {
        for provider in ModelProvider.allCases { XCTAssertTrue(SendingNotice.message(for: provider).text.contains("remembers"), provider.rawValue) }
    }
}
