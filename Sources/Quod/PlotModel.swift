import AppKit
import QuodCore

/// The plot being shown: from the selection to its picture, and what the user changes in it.
@MainActor
final class PlotModel: ObservableObject {
    enum Phase { case idle, working(String), done, failed(String) }

    @Published var phase = Phase.idle
    @Published var thumbnail: CGImage?
    @Published var report: PlotReport?
    /// Set once something was edited, until it has been drawn again.
    @Published var isEdited = false
    /// Why the last redraw failed; the old picture stays.
    @Published var redrawProblem = ""
    private var task: Task<Void, Never>?
    private var selection: Selection?
    private let finder: PaperFinder
    private let history: HistoryModel?
    private var activeHistoryID: UUID?

    init(finder: PaperFinder, history: HistoryModel? = nil) {
        self.finder = finder
        self.history = history
    }

    var isWorking: Bool { if case .working = phase { return true }; return false }
    var canReadAgain: Bool { selection != nil }

    func plot(_ rect: CGRect) {
        activeHistoryID = nil
        selection = nil
        thumbnail = nil
        run { model in
            let window = WindowInfo.under(rect)
            async let found = model.finder.paper(in: window)
            let shots = try await Capture.images(of: rect, window: window)
            model.thumbnail = shots.selection
            model.phase = .working("Reading the paper…")
            let paper = await found
            let selection = Selection(image: shots.selection, window: shots.window, paper: paper.paper, paperNote: paper.note)
            model.selection = selection
            let report = try await model.ask(selection)
            try Task.checkCancellation()
            model.report = report
            model.activeHistoryID = model.history?.record(report, thumbnail: model.thumbnail, selection: selection)
        }
    }

    /// Asks the model anew about the same selection.
    func again() {
        guard let selection else { return }
        run { model in
            let report = try await model.ask(selection)
            try Task.checkCancellation()
            model.report = report
            if let id = model.activeHistoryID {
                model.history?.update(id, plot: report)
            } else {
                model.activeHistoryID = model.history?.record(report, thumbnail: model.thumbnail, selection: selection)
            }
        }
    }

    /// Draws what was edited with Wolfram alone.
    func redraw() {
        guard let report else { return }
        task?.cancel()
        redrawProblem = ""
        phase = .working(Stage.plotting.title)
        task = Task {
            do {
                let fresh = try await Engine().replot(report)
                try Task.checkCancellation()
                self.report = fresh
                if let id = activeHistoryID { history?.update(id, plot: fresh) }
                isEdited = false
                phase = .done
            } catch { if !Task.isCancelled { (redrawProblem, phase) = (error.localizedDescription, .done) } }
        }
    }

    func show(entryID: UUID, report: PlotReport, thumbnail: CGImage?, selection: Selection?) {
        task?.cancel()
        activeHistoryID = entryID
        self.report = report
        self.thumbnail = thumbnail
        self.selection = selection
        redrawProblem = ""
        isEdited = false
        phase = .done
    }

    func cancel() {
        task?.cancel()
        if isWorking { phase = report == nil ? .idle : .done }
    }

    func edit(_ change: (inout PlotPlan) -> Void) {
        guard var changed = report else { return }
        change(&changed.plan)
        report = changed
        isEdited = true
    }

    private func ask(_ selection: Selection) async throws -> PlotReport {
        try await Engine().plot(selection) { stage in
            Task { @MainActor in if self.isWorking { self.phase = .working(stage.title) } }
        }
    }

    private func run(_ work: @escaping @MainActor (PlotModel) async throws -> Void) {
        task?.cancel()
        (report, isEdited, redrawProblem) = (nil, false, "")
        phase = .working("Capturing…")
        task = Task {
            do {
                try await work(self)
                if !Task.isCancelled { phase = .done }
            } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
        }
    }
}
