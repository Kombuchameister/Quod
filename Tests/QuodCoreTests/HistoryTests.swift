import AppKit
import SwiftUI
import XCTest
@testable import Quod
@testable import QuodCore

final class HistoryTests: XCTestCase {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "quod-history-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func samplePNG() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    private func sampleReport(title: String = "paper.pdf", page: Int = 2, verdict: Verdict = .verified) -> Report {
        let step = PlannedStep(id: 1, operation: "expand", left: "(a+b)^2", right: "a^2 + 2 a b + b^2")
        let context = [ContextItem(id: "c1", kind: .domain, latex: "a>0", wolfram: "a > 0", quote: "a > 0", grounding: .paper(page: page))]
        let plan = Plan(latex: ["(a+b)^2 = a^2 + 2ab + b^2"], context: context, steps: [step], missing: [], model: "gpt-6.1-terra")
        let result = StepResult(step: step, verdict: verdict, finding: "Proved symbolically.")
        return Report(plan: plan, results: [result], script: "script", paperTitle: title, effort: "high", page: page, limits: [], kernel: "Wolfram Engine 14", seconds: 1.5, shown: ["a > 0": "a > 0"])
    }

    private func samplePlot(image: Data, title: String = "plot.pdf", page: Int = 1, kind: PlotKind = .surface) -> PlotReport {
        let plan = PlotPlan(
            latex: ["E(k_x, k_y) = -2J(\\cos ak_x + \\cos ak_y)"],
            kind: kind,
            reason: "Shows the band over the Brillouin zone.",
            curves: [PlotCurve(id: 1, wolfram: "-2 J (Cos[a x] + Cos[a y])", label: "capE[x, y]")],
            variables: [
                PlotVariable(id: 1, name: "x", latex: "k_x", from: "-Pi", to: "Pi"),
                PlotVariable(id: 2, name: "y", latex: "k_y", from: "-Pi", to: "Pi"),
            ],
            parameters: [PlotParameter(id: 1, name: "J", latex: "J", value: "1", why: "", quote: "J = 1", grounding: .paper(page: page))],
            context: [],
            model: "gpt-6.1-terra"
        )
        return PlotReport(plan: plan, image: image, tex: ["-2J(\\cos k_x + \\cos k_y)"], plotted: ["-2 (Cos[x] + Cos[y])"], notes: [], script: "plot-script", paperTitle: title, page: page, limits: [], effort: "high", kernel: "Wolfram Engine 14", seconds: 2.3)
    }

    func testSaveLoadUpdateDeleteAndClear() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir, limit: 10)
        let png = samplePNG()

        let checkEntry = store.save(report: sampleReport(), thumbnail: png)
        let plotEntry = store.save(plot: samplePlot(image: png), thumbnail: png)
        XCTAssertEqual(store.entries().map(\.id), [plotEntry.id, checkEntry.id])

        // Verify check round-trip
        let loadedCheck = try XCTUnwrap(store.load(checkEntry))
        if case .check(let report) = loadedCheck.payload {
            XCTAssertEqual(report.overall, .verified)
            XCTAssertEqual(report.paperTitle, "paper.pdf")
            XCTAssertEqual(report.plan.model, "gpt-6.1-terra")
            XCTAssertEqual(report.effort, "high")
        } else {
            XCTFail("Expected check payload")
        }
        XCTAssertEqual(loadedCheck.thumbnail, png)

        // Verify plot round-trip and preview file
        let loadedPlot = try XCTUnwrap(store.load(plotEntry))
        if case .plot(let plot) = loadedPlot.payload {
            XCTAssertEqual(plot.plan.kind, .surface)
            XCTAssertEqual(plot.image, png)
        } else {
            XCTFail("Expected plot payload")
        }
        XCTAssertNotNil(store.plotImageURL(for: plotEntry))
        XCTAssertNotNil(store.thumbnailURL(for: plotEntry))

        // Update existing entry in place preserving thumbnail and count
        let updated = sampleReport(title: "paper.pdf", page: 2, verdict: .wrong)
        let updatedEntry = store.save(report: updated, thumbnail: nil, id: checkEntry.id)
        XCTAssertEqual(store.entries().count, 2)
        XCTAssertEqual(updatedEntry.verdict, .wrong)
        XCTAssertEqual(updatedEntry.date, checkEntry.date)
        XCTAssertEqual(updatedEntry.thumbnailFile, checkEntry.thumbnailFile)
        XCTAssertNotNil(store.thumbnailURL(for: updatedEntry))

        // Delete one entry removes its files
        store.delete(id: plotEntry.id)
        XCTAssertEqual(store.entries().map(\.id), [checkEntry.id])
        XCTAssertNil(store.plotImageURL(for: plotEntry))
        XCTAssertNil(store.thumbnailURL(for: plotEntry))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appending(path: "\(plotEntry.id.uuidString).json").path))

        // Clear removes all entries and files
        try store.clear()
        XCTAssertTrue(store.entries().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appending(path: "\(checkEntry.id.uuidString).json").path))
    }

    @MainActor
    func testClearingRemovesEveryFileWhateverTheIndexSays() throws {
        for index in [Data("not an index".utf8), Data("[]".utf8), nil] {
            let dir = try tempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = HistoryStore(directory: dir), png = samplePNG()
            store.save(report: sampleReport(), thumbnail: png)
            store.save(plot: samplePlot(image: png), thumbnail: png)
            let foreign = dir.appending(path: "notes.json")
            try Data("mine".utf8).write(to: foreign)
            let indexFile = dir.appending(path: "index.json")
            if let index { try index.write(to: indexFile) } else { try FileManager.default.removeItem(at: indexFile) }

            let model = HistoryModel(store: store)
            XCTAssertTrue(model.entries.isEmpty)
            XCTAssertTrue(model.canClear, "What is left can be cleared although nothing is listed")
            XCTAssertNil(model.clear())
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["notes.json"])
            XCTAssertFalse(model.canClear)
            // It goes on working, and clearing nothing is no problem.
            XCTAssertNil(model.clear())
            store.save(report: sampleReport(), thumbnail: nil)
            XCTAssertEqual(store.entries().count, 1)
        }
        XCTAssertNoThrow(try HistoryStore(directory: FileManager.default.temporaryDirectory.appending(path: "quod-none-\(UUID().uuidString)")).clear())
    }

    @MainActor
    func testClearingSaysWhatIsStillThere() throws {
        let dir = try tempDir()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = HistoryStore(directory: dir)
        store.save(report: sampleReport(), thumbnail: samplePNG())
        let model = HistoryModel(store: store)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        XCTAssertEqual(model.clear(), "3 files of the history could not be removed from \(dir.path).")
        XCTAssertEqual(model.entries.count, 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        XCTAssertNil(model.clear())
        XCTAssertTrue(model.entries.isEmpty)
    }

    func testPruningDropsOldEntriesAndFiles() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir, limit: 2)
        let png = samplePNG()

        let first = store.save(report: sampleReport(title: "first.pdf"), thumbnail: png)
        let second = store.save(report: sampleReport(title: "second.pdf"), thumbnail: png)
        let third = store.save(report: sampleReport(title: "third.pdf"), thumbnail: png)

        XCTAssertEqual(store.entries().map(\.id), [third.id, second.id])
        XCTAssertNil(store.thumbnailURL(for: first))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appending(path: "\(first.id.uuidString).json").path))
        XCTAssertNotNil(store.load(second))
        XCTAssertNotNil(store.load(third))
    }

    @MainActor
    func testHistoryViewRenders() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir)
        let png = samplePNG()
        let model = HistoryModel(store: store)
        model.record(sampleReport(), thumbnail: Pictures.cgImage(from: png), selection: nil)
        model.record(samplePlot(image: png), thumbnail: Pictures.cgImage(from: png), selection: nil)
        XCTAssertEqual(model.entries.count, 2)

        let view = NSHostingView(rootView: HistoryView(history: model) { _ in }.background(Color(nsColor: .windowBackgroundColor)))
        view.frame = CGRect(x: 0, y: 0, width: 580, height: 540)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
    }
}
