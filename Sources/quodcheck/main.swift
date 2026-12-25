import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import QuodCore

// Checks a selection without the app: quodcheck <paper.pdf> <page> <x,y,w,h as fractions of the page from its top left> [provider] [model]
//                                     QUOD_PLOT=out.png quodcheck <paper.pdf> <page> <x,y,w,h>   to plot instead
//                                     quodcheck --models <provider>
//                                     quodcheck --replay <jobs.json> <results.json> [wolfram|sympy]   to repeat recorded checks; asks no model
//                                     quodcheck --crop <paper.pdf> <page> <x,y,w,h> <out.png>   to see what a selection holds
//                                     quodcheck --app <name> <x,y,w,h as fractions of its frontmost window> [--find]
let arguments = CommandLine.arguments
if arguments.count >= 4, arguments[1] == "--app" {
    let numbers = arguments[3].split(separator: ",").compactMap { Double($0) }
    guard let window = WindowInfo.all.first(where: { $0.app == arguments[2] }) else { print("no window of \(arguments[2])"); exit(1) }
    let start = Date()
    async let found = PaperFinder().paper(in: window)
    guard let whole = try await Capture.images(of: window.bounds, window: window).window else { print("no picture"); exit(1) }
    let (width, height) = (Double(whole.width), Double(whole.height))
    let part = whole.cropping(to: CGRect(x: numbers[0] * width, y: numbers[1] * height, width: numbers[2] * width, height: numbers[3] * height))!
    let paper = await found
    print("\(window.app): \(paper.paper.map { "\($0.title), \($0.pages.count) pages, \($0.pages.reduce(0) { $0 + $1.count }) characters, pictures: \($0.hasPictures)" } ?? "no paper") \(paper.note ?? "")",
          "window \(whole.width)x\(whole.height)", String(format: "%.1fs", Date().timeIntervalSince(start)))
    try? Pictures.png(part)?.write(to: FileManager.default.temporaryDirectory.appending(path: "quodcheck-selection.png"))
    if arguments.contains("--find") { exit(0) }
    let report = try await Engine().check(Selection(image: part, window: whole, paper: paper.paper, paperNote: paper.note)) { print("…", $0.title) }
    print(report.overall.title, "page", report.page ?? 0, report.plan.latex, report.results.map { "\($0.verdict.title): \($0.finding)" }, report.plan.context.map { "\($0.code) <\($0.grounding)>" }, report.limits)
    exit(0)
}
if arguments.count == 3, arguments[1] == "--models", let provider = ModelProvider(rawValue: arguments[2]) {
    do { for choice in try await ModelCatalog.choices(for: provider) { print(choice.id, "|", choice.name, "|", choice.levels.joined(separator: " ")) } } catch { print("FAILED", error.localizedDescription) }
    exit(0)
}
if [4, 5].contains(arguments.count), arguments[1] == "--replay" {
    // Never "automatic": a replay that changed engines halfway would compare nothing.
    guard let engine: MathBackendPreference = ["wolfram": .wolfram, "sympy": .sympy][arguments.count > 4 ? arguments[4] : "wolfram"] else { print("The engine is wolfram or sympy."); exit(2) }
    struct Job: Codable { var name: String, paper: String, page: Int, box: [Double], recording: Recording }
    /// `answers`: how many of the recorded answers were used. The last of these is the one that was checked.
    struct Outcome: Codable { var name: String, report: Report?, error: String?, seconds: Double, answers: Int }
    final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0
        var value: Int { get { lock.withLock { number } } set { lock.withLock { number = newValue } } }
    }
    var (papers, outcomes): ([String: Paper], [Outcome]) = ([:], [])
    for job in try JSONDecoder().decode([Job].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[2]))) {
        let start = Date(), used = Count()
        do {
            guard let paper = papers[job.paper] ?? Paper(file: URL(fileURLWithPath: job.paper)), let image = selection(in: paper, page: job.page, box: job.box) else {
                throw QuodError("The paper could not be opened: \(job.paper)")
            }
            papers[job.paper] = paper
            let report = try await Engine(provider: .codex, backend: engine).replaying(job.recording) { used.value = $0 }.check(Selection(image: image.part, window: image.whole, paper: paper))
            outcomes.append(Outcome(name: job.name, report: report, error: nil, seconds: Date().timeIntervalSince(start), answers: used.value))
        } catch {
            outcomes.append(Outcome(name: job.name, report: nil, error: error.localizedDescription, seconds: Date().timeIntervalSince(start), answers: used.value))
        }
        // Written each time, so that what is done is kept if a later one stops everything.
        try JSONEncoder().encode(outcomes).write(to: URL(fileURLWithPath: arguments[3]))
    }
    print(Recording.currentPrompt)
    exit(0)
}
if arguments.count == 6, arguments[1] == "--crop" {
    guard let paper = Paper(file: URL(fileURLWithPath: arguments[2])), let page = Int(arguments[3]),
          let image = selection(in: paper, page: page, box: arguments[4].split(separator: ",").compactMap { Double($0) }), let png = Pictures.png(image.part) else { exit(1) }
    try png.write(to: URL(fileURLWithPath: arguments[5]))
    exit(0)
}
/// A page as a picture, and the part of it that stands for what was dragged over.
func selection(in paper: Paper, page: Int, box: [Double]) -> (whole: CGImage, part: CGImage)? {
    guard let data = paper.picture(ofPage: page, dpi: 190), let source = CGImageSourceCreateWithData(data as CFData, nil),
          let whole = CGImageSourceCreateImageAtIndex(source, 0, nil), box.count == 4 else { return nil }
    let (width, height) = (Double(whole.width), Double(whole.height))
    return whole.cropping(to: CGRect(x: box[0] * width, y: box[1] * height, width: box[2] * width, height: box[3] * height)).map { (whole, $0) }
}
guard arguments.count >= 4, let paper = Paper(file: URL(fileURLWithPath: arguments[1])), let page = Int(arguments[2]),
      let (image, part) = selection(in: paper, page: page, box: arguments[3].split(separator: ",").compactMap { Double($0) }) else {
    print("usage: quodcheck <paper.pdf> <page> <x,y,w,h> [codex|claude|gemini] [model]")
    exit(2)
}
let backendEnv = ProcessInfo.processInfo.environment["QUOD_BACKEND"]?.lowercased()
let backendPref: MathBackendPreference = switch backendEnv {
case "wolfram": .wolfram
case "sympy": .sympy
case "auto", "automatic": .automatic
default: .current
}
var engine = Engine(provider: arguments.count > 4 ? ModelProvider(rawValue: arguments[4]) ?? .current : .current, model: arguments.count > 5 ? arguments[5] : nil,
                    effort: ProcessInfo.processInfo.environment["QUOD_EFFORT"], backend: backendPref)
let begun = Date()
do {
    // QUOD_RECORD=<file> keeps the model's answers there, for --replay.
    if let file = ProcessInfo.processInfo.environment["QUOD_RECORD"] {
        engine = engine.recording { try? JSONEncoder().encode($0).write(to: URL(fileURLWithPath: file)) }
    }
    let alone = ProcessInfo.processInfo.environment["QUOD_SELECTION_ONLY"] != nil
    // QUOD_PLOT=<file.png> draws the selection instead of checking it, and writes the picture there.
    if let target = ProcessInfo.processInfo.environment["QUOD_PLOT"] {
        let plot = try await engine.plot(Selection(image: part, window: alone ? nil : image, paper: alone ? nil : paper)) { print(String(format: "%5.1fs", Date().timeIntervalSince(begun)), $0.title) }
        try plot.image.write(to: URL(fileURLWithPath: target))
        print("\(plot.plan.kind.title): \(plot.plan.reason)  \(ModelProvider.label(plot.plan.model, plot.effort))  \(plot.kernel)  \(String(format: "%.1f", plot.seconds))s")
        print(Plotter.call(plot.plan))
        for note in plot.notes + plot.limits { print("  note:", note) }
        exit(0)
    }
    let report = try await engine.check(Selection(image: part, window: alone ? nil : image, paper: alone ? nil : paper)) { print(String(format: "%5.1fs", Date().timeIntervalSince(begun)), $0.title) }
    print("\(report.overall.title.uppercased())  page \(report.page.map(String.init) ?? "?")  \(ModelProvider.label(report.plan.model, report.effort))  \(report.kernel)  \(String(format: "%.1f", report.seconds))s")
    print("LaTeX:", report.plan.latex.joined(separator: "\n       "))
    if !report.plan.defines.isEmpty { print("  defines:", report.plan.defines) }
    for item in report.plan.context { print("  [\(item.id)] \(item.kind.rawValue) \(item.code)   <\(item.grounding)> \"\(item.quote.replacingOccurrences(of: "\n", with: " "))\"") }
    for item in report.plan.missing { print("  missing \(item.latex): \(item.why)") }
    for result in report.results {
        print("  \(result.id). \(result.verdict.title): \(result.step.claim ?? "\(result.step.left)  ==  \(result.step.right)")\n     \(result.finding)")
        if !result.statement.isEmpty { print("     \(Checker.laidOut(result.statement))  ->  \(result.decided)\(result.asWritten ? " (as written)" : "")") }
        for item in result.evidence ?? [] { print("     \(item.label): \(Checker.laidOut(item.code))  ->  \(item.returned)") }
        if !result.step.equations.isEmpty { print("     equations: \(result.step.equations)\n     with definitions: \(result.worked)\n     solved: \(result.solved)") }
    }
    for limit in report.limits { print("  limit:", limit) }
} catch {
    print("FAILED", error.localizedDescription)
    exit(1)
}
