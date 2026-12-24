import AppKit
import QuodCore
import SwiftUI

let demoDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DEMO"]!)

@main
struct DemoMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                switch CommandLine.arguments[1] {
                case "prep": try await prep(CommandLine.arguments[2])
                case "states": try await states(CommandLine.arguments[2])
                case "frames": try Film().run(Int(CommandLine.arguments[2])!, Int(CommandLine.arguments[3])!, CommandLine.arguments[4])
                default: break
                }
                exit(0)
            } catch { print("FAILED", error); exit(1) }
        }
        app.run()
    }
}

func load<T: Decodable>(_ name: String, _ type: T.Type) throws -> T { try JSONDecoder().decode(T.self, from: Data(contentsOf: demoDir.appending(path: name))) }
func store<T: Encodable>(_ value: T, _ name: String) throws { try JSONEncoder().encode(value).write(to: demoDir.appending(path: name)) }

let boxes: [String: [Double]] = ["wrong": [0.40, 0.264, 0.20, 0.043], "verified": [0.33, 0.444, 0.34, 0.046], "line": [0.35, 0.173, 0.30, 0.046], "surface": [0.30, 0.629, 0.40, 0.041]]
/// How long each took when the model read it.
let measured = ["wrong": 22.3, "verified": 20.7, "line": 23.1, "surface": 27.2]

func demoSelection(_ name: String) throws -> Selection {
    let paper = Paper(file: demoDir.appending(path: "resonance-and-ripples.pdf"))!
    let whole = Pictures.cgImage(from: paper.picture(ofPage: 2, dpi: 190)!)!
    let b = boxes[name]!, (w, h) = (Double(whole.width), Double(whole.height))
    let part = whole.cropping(to: CGRect(x: b[0] * w, y: b[1] * h, width: b[2] * w, height: b[3] * h))!
    return Selection(image: part, window: whole, paper: paper)
}

func prep(_ name: String) async throws {
    let engine = Engine(provider: .codex, backend: .wolfram)
    let replay = engine.replaying(try load(name + ".json", Recording.self))
    if name == "wrong" || name == "verified" {
        var report = try await replay.check(try demoSelection(name)) { _ in }
        report.seconds = measured[name]!; report.effort = "medium"
        try store(report, name + "-report.json"); return
    }
    var report = try await replay.plot(try demoSelection(name)) { _ in }
    report.seconds = measured[name]!; report.effort = "medium"
    try store(report, name + "-report.json")
    if name == "surface" {
        for kind in [PlotKind.density, .contour] {
            var next = report; next.plan.kind = kind
            try store(try await engine.replot(next), "surface-\(kind.rawValue)-report.json")
        }
    } else {
        for value in ["0.2", "0.1"] {
            var next = report
            let at = next.plan.parameters.firstIndex { $0.latex.contains("gamma") }!
            next.plan.parameters[at].value = value; next.plan.parameters[at].grounding = .user
            try store(try await engine.replot(next), "line-\(value)-report.json")
        }
    }
}

@MainActor func snapshot(_ window: NSWindow) -> CGImage {
    let view = window.contentView!.superview!
    window.displayIfNeeded(); view.layoutSubtreeIfNeeded()
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = view.bounds.size
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep.cgImage!
}

/// The panel's own window, far taller than on screen, so that all it scrolls over is in one picture.
@MainActor func states(_ name: String) async throws {
    NSApp.appearance = NSAppearance(named: .darkAqua)
    UserDefaults.standard.register(defaults: ["showsScript": true, "showsPlotScript": false])
    let s = try demoSelection(name)
    func save(_ panel: NSWindow, _ file: String, wait: Double = 0.45) async throws {
        try await Task.sleep(for: .seconds(wait))
        try Pictures.png(snapshot(panel))!.write(to: demoDir.appending(path: "st/\(name)-\(file).png"))
    }
    let reader = "Reading the maths and its context with \(ModelProvider.label("gpt-6.1-terra", "medium"))…"
    if name == "wrong" || name == "verified" {
        let model = CheckModel()
        let panel = ResultPanel(title: "Quod", kind: .check, content: ResultView(model: model), toolbar: CheckToolbar(model: model, onPin: {}))
        panel.setContentSize(CGSize(width: 500, height: 2400))
        model.thumbnail = s.image
        for (i, stage) in ["Capturing…", "Reading the paper…", Stage.reading.title, reader, Stage.checking.title].enumerated() {
            model.phase = .working(stage); try await save(panel, "w\(i)")
        }
        model.show(entryID: UUID(), report: try load(name + "-report.json", Report.self), thumbnail: s.image, selection: s)
        try await save(panel, "done", wait: 1); return
    }
    let model = PlotModel(finder: PaperFinder())
    let panel = ResultPanel(title: "Quod Plot", kind: .plot, content: PlotView(model: model), toolbar: PlotToolbar(model: model, onPin: {}))
    panel.setContentSize(CGSize(width: 540, height: 2400))
    model.thumbnail = s.image
    for (i, stage) in ["Capturing…", "Reading the paper…", Stage.reading.title, reader, Stage.plotting.title].enumerated() {
        model.phase = .working(stage); try await save(panel, "w\(i)")
    }
    func show(_ file: String) throws { model.show(entryID: UUID(), report: try load(file + "-report.json", PlotReport.self), thumbnail: s.image, selection: s) }
    try show(name); try await save(panel, "done", wait: 1)
    if name == "surface" {
        for (i, kind) in [PlotKind.contour, .density].enumerated() {
            model.edit { $0.kind = kind }; model.phase = .working(Stage.plotting.title); try await save(panel, "r\(i)")
            try show("surface-\(kind.rawValue)"); try await save(panel, kind.rawValue, wait: 1)
        }
    } else {
        for i in 1...20 {
            let value = 0.4 - 0.3 * Double(i) / 20
            model.edit { plan in
                let at = plan.parameters.firstIndex { $0.latex.contains("gamma") }!
                (plan.parameters[at].value, plan.parameters[at].grounding) = (PlotMathValue.format(value), .user)
            }
            try await save(panel, "e\(i)", wait: 0.25)
        }
        model.phase = .working(Stage.plotting.title); try await save(panel, "r0")
        let fresh = try load("line-0.1-report.json", PlotReport.self)
        (model.report, model.isEdited, model.phase) = (fresh, false, .done); try await save(panel, "fresh", wait: 1)
    }
}
