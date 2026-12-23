import AppKit
import QuodCore

/// The check being shown: from the selection to its result, and what the user changes in it.
@MainActor
final class CheckModel: ObservableObject {
    enum Phase { case idle, working(String), done, failed(String) }

    @Published var phase = Phase.idle
    @Published var thumbnail: CGImage?
    @Published var report: Report?
    /// Set once something was edited, until Wolfram has checked it again.
    @Published var isEdited = false
    private var task: Task<Void, Never>?
    private var selection: Selection?
    private let history: HistoryModel?
    private var activeHistoryID: UUID?
    let finder = PaperFinder()

    init(history: HistoryModel? = nil) { self.history = history }

    var isWorking: Bool { if case .working = phase { return true }; return false }
    var canReadAgain: Bool { selection != nil }

    func check(_ rect: CGRect) {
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
                model.history?.update(id, report: report)
            } else {
                model.activeHistoryID = model.history?.record(report, thumbnail: model.thumbnail, selection: selection)
            }
        }
    }

    /// Checks what was edited with Wolfram alone.
    func recheck() {
        guard let report else { return }
        task?.cancel()
        phase = .working(Stage.checking.title)
        task = Task {
            do {
                let fresh = try await Engine().recheck(report)
                try Task.checkCancellation()
                self.report = fresh
                if let id = activeHistoryID { history?.update(id, report: fresh) }
                isEdited = false
                phase = .done
            } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
        }
    }

    func show(entryID: UUID, report: Report, thumbnail: CGImage?, selection: Selection?) {
        task?.cancel()
        activeHistoryID = entryID
        self.report = report
        self.thumbnail = thumbnail
        self.selection = selection
        isEdited = false
        phase = .done
    }

    func cancel() {
        task?.cancel()
        if isWorking { phase = report == nil ? .idle : .done }
    }

    func edit(_ change: (inout Plan) -> Void) {
        guard var changed = report else { return }
        change(&changed.plan)
        report = changed
        isEdited = true
    }

    private func ask(_ selection: Selection) async throws -> Report {
        try await Engine().check(selection) { stage in
            Task { @MainActor in if self.isWorking { self.phase = .working(stage.title) } }
        }
    }

    private func run(_ work: @escaping @MainActor (CheckModel) async throws -> Void) {
        task?.cancel()
        (report, isEdited) = (nil, false)
        phase = .working("Capturing…")
        task = Task {
            do {
                try await work(self)
                if !Task.isCancelled { phase = .done }
            } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
        }
    }
}
