import AppKit
import QuodCore

/// The plot being shown: from the selection to its picture, and what the user changes in it.
@MainActor
final class PlotModel: ObservableObject {
    enum Phase { case idle, working(String), done, failed(String) }

    @Published var phase = Phase.idle
    @Published var thumbnail: CGImage?
    @Published var report: PlotReport?
    /// Snapshot of the initial plan returned by the model (or loaded from history) so Reset restores values and ranges.
    @Published private(set) var originalPlan: PlotPlan?
    /// Set once something was edited, until it has been drawn again.
    @Published var isEdited = false
    /// Why the last redraw, refine, or PDF attach failed; the old picture stays.
    @Published var redrawProblem = ""
    private var task: Task<Void, Never>?
    private(set) var selection: Selection?
    private var sourceKey: String?
    /// The window the selection was made in, to read it again once an attached PDF is removed.
    private var window: WindowInfo?
    /// Whether it came from the clipboard, so that `window` was only in front then and need not be where it was copied from.
    private var isCopied = false
    /// The selection as it was before a PDF was attached to this result alone, which is not remembered for a window.
    private var withoutPDF: Selection?
    private let finder: PaperFinder
    private let outside: Outside
    private let history: HistoryModel?
    private let glossary: GlossaryModel?
    private var activeHistoryID: UUID?
    private var cachedPreviewPaper: (key: String, paper: Paper)?

    init(finder: PaperFinder, history: HistoryModel? = nil, glossary: GlossaryModel? = nil, outside: Outside = Outside()) {
        self.finder = finder
        self.history = history
        self.glossary = glossary
        self.outside = outside
    }

    var isWorking: Bool { if case .working = phase { return true }; return false }
    var canReadAgain: Bool { selection != nil }
    /// Until what was edited has been drawn again, the plan and the results do not belong together, so they are not given out as one.
    var canExport: Bool { report != nil && !isEdited }
    var canAttachPDF: Bool { selection != nil }
    var canDetachPDF: Bool { selection != nil && (withoutPDF != nil || sourceKey != nil) && report?.contextStatus == .attachedPDF }

    var canResetValues: Bool {
        guard let current = report?.plan, let original = originalPlan else { return false }
        return current.parameters != original.parameters || current.variables != original.variables
    }

    var canResetRange: Bool {
        guard let current = report?.plan, let original = originalPlan else { return false }
        return current.variables != original.variables
    }

    /// Paper instance suitable for rendering `Page N` quote preview popovers (even for reopened history items).
    var previewPaper: Paper? {
        if let paper = selection?.paper, paper.hasPictures { return paper }
        guard let key = report?.paperKey, key.hasPrefix("/") else { return nil }
        if let cached = cachedPreviewPaper, cached.key == key { return cached.paper }
        guard FileManager.default.isReadableFile(atPath: key), let loaded = Paper(file: URL(fileURLWithPath: key)) else { return nil }
        cachedPreviewPaper = (key, loaded)
        return loaded
    }

    func makePinnedCopy() -> PlotModel {
        let copy = PlotModel(finder: finder, history: history, glossary: glossary, outside: outside)
        copy.phase = phase
        copy.thumbnail = thumbnail
        copy.report = report
        copy.originalPlan = originalPlan
        copy.isEdited = isEdited
        copy.redrawProblem = redrawProblem
        copy.selection = selection
        copy.sourceKey = sourceKey
        copy.window = window
        (copy.isCopied, copy.withoutPDF) = (isCopied, withoutPDF)
        // What is changed in the pinned window is kept beside the original, not over it.
        copy.activeHistoryID = nil
        copy.cachedPreviewPaper = cachedPreviewPaper
        return copy
    }

    func resetValues() {
        guard var current = report, let original = originalPlan else { return }
        current.plan.parameters = original.parameters
        current.plan.variables = original.variables
        report = current
        isEdited = true
        redraw()
    }

    func resetRange() {
        guard var current = report, let original = originalPlan else { return }
        current.plan.variables = original.variables
        report = current
        isEdited = true
        redraw()
    }

    /// Sends to `provider`, which the user agreed to before the selection was made.
    func plot(_ rect: CGRect, with provider: ModelProvider) {
        activeHistoryID = nil
        selection = nil
        sourceKey = nil
        (isCopied, withoutPDF) = (false, nil)
        thumbnail = nil
        run { model in
            let window = WindowInfo.under(rect)
            model.window = window
            async let found = model.outside.paper(model.finder, window)
            let shots = try await model.outside.images(rect, window)
            // A plot that was replaced by another meanwhile sends nothing and leaves what the new one shows alone.
            try Task.checkCancellation()
            model.thumbnail = shots.selection
            model.phase = .working("Reading the paper…")
            let paper = await found
            try Task.checkCancellation()
            model.sourceKey = paper.sourceKey
            let selection = Selection(image: shots.selection, window: shots.window, paper: paper.paper,
                                      paperNote: paper.note, contextStatus: paper.status)
            model.selection = selection
            let report = try await model.ask(selection, provider)
            try Task.checkCancellation()
            model.report = report
            model.originalPlan = report.plan
            model.recordGlossary(for: report)
            model.activeHistoryID = model.history?.record(report, thumbnail: model.thumbnail, selection: selection)
        }
    }

    /// Plots a formula image or LaTeX/text currently on the clipboard, with the paper in the frontmost window if it is the one copied from.
    func plotClipboard(with provider: ModelProvider, from pasteboard: NSPasteboard = .general) {
        let clipImage = NSImage(pasteboard: pasteboard)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let clipText = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clipImage != nil || (clipText?.isEmpty == false) else {
            task?.cancel()
            activeHistoryID = nil
            selection = nil
            thumbnail = nil
            report = nil
            originalPlan = nil
            phase = .failed("The clipboard does not contain an image or text to plot.")
            return
        }

        activeHistoryID = nil
        selection = nil
        sourceKey = nil
        (isCopied, withoutPDF) = (true, nil)
        thumbnail = clipImage
        cachedPreviewPaper = nil
        run { model in
            let frontWindow = WindowInfo.all.first { $0.pid != getpid() }
            model.window = frontWindow
            let found = try await model.outside.paper(forCopied: clipImage == nil ? clipText : nil, model.finder, frontWindow)
            model.sourceKey = found.sourceKey
            let sel: Selection
            if let clipImage {
                sel = Selection(image: clipImage, window: nil, paper: found.paper, paperNote: found.note, contextStatus: found.status)
            } else {
                sel = Selection(clipboardText: clipText ?? "", paper: found.paper, paperNote: found.note, contextStatus: found.status)
            }
            model.selection = sel
            let report = try await model.ask(sel, provider)
            try Task.checkCancellation()
            model.report = report
            model.originalPlan = report.plan
            model.recordGlossary(for: report)
            model.activeHistoryID = model.history?.record(report, thumbnail: model.thumbnail, selection: sel)
        }
    }

    /// Asks the model anew about the same selection.
    func again() {
        guard let selection, let provider = outside.agreed() else { return }
        run { model in
            let report = try await model.ask(selection, provider)
            try Task.checkCancellation()
            model.report = report
            model.originalPlan = report.plan
            model.recordGlossary(for: report)
            model.save(report)
        }
    }

    /// Draws what was edited with the active math engine alone.
    func redraw() {
        guard let report else { return }
        task?.cancel()
        redrawProblem = ""
        let stageBackend: ActiveMathBackend = MathBackendPreference.current == .sympy ? .sympy : .wolfram
        phase = .working(Stage.plottingBackend(stageBackend).title)
        task = Task {
            do {
                let fresh = try await Engine(provider: .current, effort: ModelProvider.current.plotEffort, glossary: glossary?.store).replot(report)
                try Task.checkCancellation()
                self.report = fresh
                recordGlossary(for: fresh)
                save(fresh)
                isEdited = false
                phase = .done
            } catch { if !Task.isCancelled { (redrawProblem, phase) = (error.localizedDescription, .done) } }
        }
    }

    /// Updates the current plot with a natural-language or LaTeX instruction.
    func refine(_ instruction: String) {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let current = report, let provider = outside.agreed() else { return }
        task?.cancel()
        redrawProblem = ""
        phase = .working("Updating with \(provider.plotLabel)…")
        task = Task {
            do {
                let fresh = try await outside.engine(provider, provider.plotEffort, glossary?.store).refine(current, instruction: trimmed, selection: selection) { stage in
                    Task { @MainActor in if self.isWorking { self.phase = .working(stage.title) } }
                }
                try Task.checkCancellation()
                self.report = fresh
                self.originalPlan = fresh.plan
                recordGlossary(for: fresh)
                save(fresh)
                isEdited = false
                phase = .done
            } catch {
                if !Task.isCancelled {
                    redrawProblem = error.localizedDescription
                    phase = .done
                }
            }
        }
    }

    /// Runs the plot again with a PDF of the user's. It is remembered for the window that was read, or else used for this result only.
    func attachPDF(_ url: URL) {
        guard let currentSelection = selection else { return }
        guard let paper = Paper(file: url) else {
            redrawProblem = "That file could not be opened as a PDF."
            return
        }
        guard let provider = outside.agreed() else { return }
        var updatedSelection = currentSelection
        updatedSelection.paper = paper
        updatedSelection.paperNote = nil
        updatedSelection.contextStatus = .attachedPDF
        let attached = updatedSelection
        let (finder, key) = (finder, isCopied ? nil : sourceKey)
        readAgain("Reading the attached PDF…", with: provider, withoutPDF: key == nil ? withoutPDF ?? currentSelection : nil) {
            await finder.attach(paper, for: key, fileURL: url)
            return attached
        }
    }

    /// Runs the plot again without the attached PDF: as before it, or, if a window's PDF was used, on what the window shows.
    func detachPDF() {
        guard let currentSelection = selection, withoutPDF != nil || sourceKey != nil, let provider = outside.agreed() else { return }
        if let withoutPDF {
            readAgain("Reading the paper…", with: provider) { withoutPDF }
            return
        }
        let (finder, window, outside, key, isCopied) = (finder, window, outside, sourceKey, isCopied)
        readAgain("Reading the paper…", with: provider) {
            await finder.detach(key)
            var found = isCopied ? try await outside.paper(forCopied: currentSelection.clipboardText, finder, window) : await outside.paper(finder, window)
            // The window may show something else by now.
            if !isCopied, found.sourceKey != key {
                found = .init(status: .selectionOnly(reason: "The window now shows something else."), sourceKey: key)
            }
            var fresh = currentSelection
            (fresh.paper, fresh.paperNote, fresh.contextStatus) = (found.paper, found.paper == nil ? nil : found.note, found.status)
            return fresh
        }
    }

    private func readAgain(_ stage: String, with provider: ModelProvider, withoutPDF: Selection? = nil,
                           _ reread: @escaping @Sendable () async throws -> Selection) {
        task?.cancel()
        redrawProblem = ""
        phase = .working(stage)
        task = Task {
            do {
                let updatedSelection = try await reread()
                try Task.checkCancellation()
                let fresh = try await ask(updatedSelection, provider)
                try Task.checkCancellation()
                // Together, so that the old result keeps its own paper if this fails.
                (selection, report, self.withoutPDF) = (updatedSelection, fresh, withoutPDF)
                originalPlan = fresh.plan
                recordGlossary(for: fresh)
                save(fresh)
                isEdited = false
                phase = .done
            } catch {
                if !Task.isCancelled {
                    redrawProblem = error.localizedDescription
                    phase = .done
                }
            }
        }
    }

    /// Writes a result over the one in history that it came from, or records it as a new one.
    private func save(_ report: PlotReport) {
        if let id = activeHistoryID {
            history?.update(id, plot: report, selection: selection)
        } else {
            activeHistoryID = history?.record(report, thumbnail: thumbnail, selection: selection)
        }
    }

    func show(entryID: UUID, report: PlotReport, thumbnail: CGImage?, selection: Selection?) {
        task?.cancel()
        activeHistoryID = entryID
        self.report = report
        self.originalPlan = report.plan
        self.thumbnail = thumbnail
        self.selection = selection
        self.sourceKey = nil
        self.window = nil
        (isCopied, withoutPDF) = (false, nil)
        self.cachedPreviewPaper = nil
        redrawProblem = ""
        isEdited = false
        phase = .done
    }

    func cancel() {
        task?.cancel()
        if isWorking { phase = report == nil ? .idle : .done }
    }

    func confirmContext(_ id: String) {
        guard var changed = report,
              let index = changed.plan.context.firstIndex(where: { $0.id == id }) else { return }
        changed.plan.context[index].grounding = .user
        report = changed
        isEdited = true
        recordGlossary(for: changed)
    }

    func edit(_ change: (inout PlotPlan) -> Void) {
        guard var changed = report else { return }
        change(&changed.plan)
        report = changed
        isEdited = true
    }

    private func recordGlossary(for report: PlotReport) {
        guard let key = report.paperKey, let title = report.paperTitle else { return }
        glossary?.record(items: report.plan.context, for: key, paperTitle: title)
    }

    private func ask(_ selection: Selection, _ provider: ModelProvider) async throws -> PlotReport {
        try await outside.engine(provider, provider.plotEffort, glossary?.store).plot(selection) { stage in
            Task { @MainActor in if self.isWorking { self.phase = .working(stage.title) } }
        }
    }

    private func run(_ work: @escaping @MainActor (PlotModel) async throws -> Void) {
        task?.cancel()
        (report, originalPlan, isEdited, redrawProblem) = (nil, nil, false, "")
        phase = .working("Capturing…")
        task = Task {
            do {
                try Task.checkCancellation()
                try await work(self)
                if !Task.isCancelled { phase = .done }
            } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
        }
    }
}
