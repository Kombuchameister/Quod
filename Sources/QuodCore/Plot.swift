import CoreGraphics
import Foundation

public enum PlotKind: String, Sendable, CaseIterable, Codable {
    case line, parametric, surface, contour, density, vector, implicit

    public var title: String {
        switch self {
        case .line: "Line Plot"
        case .parametric: "Path"
        case .surface: "3D Surface"
        case .contour: "Contour Plot"
        case .density: "Density Plot"
        case .vector: "Field Lines"
        case .implicit: "Implicit Curve"
        }
    }
    /// How many variables are plotted over.
    var dimensions: Int { self == .line || self == .parametric ? 1 : 2 }
}

/// One thing drawn, as Wolfram code, and what to call it.
public struct PlotCurve: Sendable, Hashable, Identifiable, Codable {
    public var id: Int
    public var wolfram: String
    public var label: String
}

/// What is plotted over, and from where to where, both as Wolfram code.
public struct PlotVariable: Sendable, Hashable, Identifiable, Codable {
    public var id: Int
    public var name: String
    public var latex: String
    public var from: String
    public var to: String
}

/// A constant that needed a number. Where the paper doesn't state it, the number only illustrates.
public struct PlotParameter: Sendable, Hashable, Identifiable, Codable {
    public var id: Int
    public var name: String
    public var latex: String
    public var value: String
    public var why: String
    public var quote: String
    public var grounding: Grounding
}

/// What the model proposes to draw. It gives no plotting code: Quod writes that, so that what is drawn is what is listed.
public struct PlotPlan: Sendable, Codable {
    public var latex: [String]
    public var kind: PlotKind
    /// Why this picture, in a sentence.
    public var reason: String
    public var curves: [PlotCurve]
    public var variables: [PlotVariable]
    public var parameters: [PlotParameter]
    public var context: [ContextItem]
    public var logX = false
    public var logY = false
    public var model: String
}

public struct PlotReport: Sendable, Codable {
    public var plan: PlotPlan
    /// The picture, as PNG.
    public var image: Data
    /// What is drawn, with the definitions put in and the constants by name, as TeX.
    public var tex: [String]
    /// The same with the numbers put in: the exact expressions Wolfram drew.
    public var plotted: [String]
    /// What Wolfram says about the picture, such as a complex quantity split into its parts.
    public var notes: [String]
    public var script: String
    public var paperTitle: String?
    public var page: Int?
    public var limits: [String]
    public var effort = ""
    public var kernel: String
    public var seconds: Double
    /// Stable paper identifier used for glossary persistence (optional for backwards compatibility with saved history).
    public var paperKey: String? = nil
    /// How the paper context was obtained (optional for backwards compatibility with saved history).
    public var contextStatus: ContextStatus? = nil
    /// Which math backend generated this plot (optional for backwards compatibility with saved history).
    public var backend: ActiveMathBackend? = nil
}

enum PlotPlanner {
    static let system = #"""
    You prepare a picture of maths from a research paper, to be drawn by Wolfram Language. The reader selected part of a page and \
    wants to see how it behaves. You don't write plotting code: you give expressions, ranges and values, and a program draws them. \
    Draw what a physicist reading this paper would sketch to understand it.

    You get the text of the paper by page (its prose is reliable, its maths is often scrambled), pictures of some pages, and a \
    picture of the selection. Read all maths from the pictures.

    latex: the maths in the selection, one entry per printed line, exactly as printed, without dollar signs.

    kind: the simplest picture that shows what matters.
    - "line": quantities against one variable. The usual choice: a function of frequency, time, position, momentum or temperature.
    - "parametric": a path or trajectory. curves are the coordinates x(t), y(t) and optionally z(t), in that order.
    - "surface" (3D), "contour" or "density": one quantity over two variables. Use these only when both variables matter, such as \
      position and time, or two momenta; else a line plot.
    - "vector": a field in the plane. curves are its two components.
    - "implicit": a relation between two variables, such as an energy shell or a phase boundary. curves are equations with ==.
    reason: one short sentence on why this picture.

    curves: what is drawn. wolfram is the expression, transcribed directly from what is printed: usually the right side of the \
    selected formula. Never simplify, repair or rescale it, and leave integrals, derivatives and sums as Integrate, D and Sum. \
    label_wl is what to call it, such as \[Chi][\[Omega]]. A complex quantity is written as printed; the program draws its real and \
    imaginary parts. When the paper is about its magnitude or phase, give Abs[...] and Arg[...] curves instead. To compare regimes \
    that the paper contrasts, give one curve per regime with that constant's number written into it, and say the number in label_wl.

    variables: what is plotted over, one for line and parametric, two otherwise, in the order horizontal then vertical. name_wl is a \
    name or a Subscript. from_wl and to_wl choose a range that shows the features (resonances, thresholds, asymptotes); they may use \
    the names of parameters, such as 3 Subscript[\[Omega], 0].

    parameters: every constant left in the curves and ranges once the definitions are put in, each with a number in value_wl. Use the \
    value the paper states, with quote (copied character for character from the page text) and page. Otherwise choose one that shows \
    the typical behaviour, for example weak damping where the paper speaks of a resonance, leave quote empty, and say why in one \
    short sentence. Values must respect the conditions the paper states. Dimensionless units are fine.

    context: the definitions and conditions the maths needs. One entry per fact:
    - kind "definition": a name that stands for something, such as \tau = R C or f(x) = x^2. symbol_wl is the name, parameters its \
      arguments (empty unless it is a function), wolfram the value.
    - kind "domain": a condition such as m > 0; wolfram is a predicate.
    - source "paper" when the paper says it, with quote and page; "selection" when the selection itself says it; "inferred" when you \
      supply it. quote: about 4 to 15 words, copied character for character from the page text; empty for "inferred".
    - The plotted formula itself is never a definition: it is the curve.
    - A function the paper gives no form for gets a simple representative one, as an "inferred" definition.

    log_x, log_y: true for a line plot whose axis is better logarithmic, as when it spans decades.

    need_pages: pages whose picture you need because their maths matters and is unreadable in the text. Usually empty.

    problem: why nothing can be drawn (no maths, unreadable, nothing that varies); else empty.

    \#(Planner.syntax)
    """#

    static let schema: JSONValue = {
        let (string, list, object) = (Planner.string, Planner.list, Planner.object)
        let curve = object(["wolfram": string(nil), "label_wl": string(nil)])
        let variable = object(["name_wl": string(nil), "latex": string(nil), "from_wl": string(nil), "to_wl": string(nil)])
        let parameter = object(["name_wl": string(nil), "latex": string(nil), "value_wl": string(nil), "why": string(nil), "quote": string(nil),
                                "page": Planner.orNull("integer")])
        let flag: JSONValue = .object(["type": .string("boolean")])
        return object(["latex": list(string(nil)), "kind": string(PlotKind.allCases.map(\.rawValue)), "reason": string(nil),
                       "curves": list(curve), "variables": list(variable), "parameters": list(parameter), "context": list(Planner.contextEntry),
                       "log_x": flag, "log_y": flag, "need_pages": list(.object(["type": .string("integer")])), "problem": string(nil)])
    }()

    static func plan(from answer: JSONValue, model: String, paper: Paper?, page: Int?, screen: String) throws -> PlotPlan {
        let items = { (key: String) in answer[key]?.arrayValue ?? [] }
        let curves = items("curves").compactMap { item in item["wolfram"]?.text.map { (wolfram: $0, label: item["label_wl"]?.text ?? "") } }
            .enumerated().map { PlotCurve(id: $0.offset + 1, wolfram: $0.element.wolfram, label: $0.element.label) }
        let variables = items("variables").compactMap { item -> (String, String, String, String)? in
            guard let name = item["name_wl"]?.text, let from = item["from_wl"]?.text, let to = item["to_wl"]?.text else { return nil }
            return (name, Planner.bare(item["latex"]?.text ?? name), from, to)
        }.enumerated().map { PlotVariable(id: $0.offset + 1, name: $0.element.0, latex: $0.element.1, from: $0.element.2, to: $0.element.3) }
        let kind = answer["kind"]?.stringValue.flatMap(PlotKind.init) ?? .line
        guard !curves.isEmpty, variables.count >= kind.dimensions else {
            throw QuodError(answer["problem"]?.text ?? "Nothing was found to plot in the selection.")
        }
        let parameters = items("parameters").compactMap { item -> PlotParameter? in
            guard let name = item["name_wl"]?.text, let value = item["value_wl"]?.text else { return nil }
            let quote = item["quote"]?.text ?? ""
            return PlotParameter(id: 0, name: name, latex: Planner.bare(item["latex"]?.text ?? name), value: value, why: item["why"]?.text ?? "",
                                 quote: quote, grounding: Planner.grounding(of: quote, hint: item["page"]?.intValue ?? page, paper: paper, screen: screen))
        }.enumerated().map { offset, parameter in var numbered = parameter; numbered.id = offset + 1; return numbered }
        return PlotPlan(latex: items("latex").compactMap(\.text).map(Planner.bare), kind: kind, reason: answer["reason"]?.text ?? "",
                        curves: curves, variables: Array(variables.prefix(kind.dimensions)), parameters: parameters,
                        context: Planner.context(from: answer, paper: paper, page: page, screen: screen).items,
                        logX: answer["log_x"]?.boolValue ?? false, logY: answer["log_y"]?.boolValue ?? false, model: model)
    }
}

public enum Plotter {
    /// The part of the script that differs from plot to plot.
    public static func call(_ plan: PlotPlan) -> String {
        let used = plan.context.filter(\.isEnabled)
        func held(_ lines: [String]) -> String { "Hold[\(lines.joined(separator: ",\n    "))]" }
        func flag(_ value: Bool) -> String { value ? "True" : "False" }
        return """
        quodPlot[
          \(held(used.filter { $0.kind == .definition }.map(\.code))),
          \(held(plan.parameters.map { "\($0.name) :> (\($0.value))" })),
          \(held(used.filter { $0.kind == .domain }.map(\.code))),
          "\(plan.kind.rawValue)",
          \(held(plan.variables.map { "{\($0.name), \($0.from), \($0.to)}" })),
          Hold[{\(plan.curves.map(\.wolfram).joined(separator: ",\n    "))}],
          Hold[{\(plan.curves.map { $0.label.isEmpty ? "\($0.id)" : $0.label }.joined(separator: ", "))}],
          \(flag(plan.logX)), \(flag(plan.logY))]
        """
    }

    static func core() throws -> String {
        try String(contentsOf: WolframRunner.resource("plot.wl"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The script to repeat the plot with: pasted into a notebook it shows the picture.
    public static func script(_ plan: PlotPlan) throws -> String { try core() + "\n\n" + call(plan) + "[\"graphic\"]" }

    static func run(_ plan: PlotPlan, with runner: WolframRunner) async throws
        -> (image: Data, tex: [String], plotted: [String], notes: [String], answer: WolframRunner.Answer) {
        let answer = try await runner.run(core() + "\n\nquodRender[\(call(plan))]")
        guard let drawn = try? JSONValue.parse(Data(answer.text.utf8)), drawn.objectValue != nil else { throw QuodError("Wolfram's picture couldn't be read.") }
        if let problem = drawn["error"]?.stringValue { throw WolframRefusal(message: problem) }
        guard let encoded = drawn["png"]?.stringValue, let image = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters), !image.isEmpty else {
            throw WolframRefusal(message: "Wolfram drew no picture. \(answer.text.prefix(200))")
        }
        func strings(_ key: String) -> [String] { drawn[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        return (image, strings("tex").map(Checker.tidy), strings("plotted"), strings("notes"), answer)
    }

    public static func exportPDF(_ plan: PlotPlan, with runner: WolframRunner = WolframRunner()) async throws -> Data {
        let answer = try await runner.run(core() + "\n\nquodRenderPDF[\(call(plan))]")
        guard let drawn = try? JSONValue.parse(Data(answer.text.utf8)), drawn.objectValue != nil else {
            throw QuodError("Wolfram's PDF couldn't be read.")
        }
        if let problem = drawn["error"]?.stringValue { throw WolframRefusal(message: problem) }
        guard let encoded = drawn["pdf"]?.stringValue,
              let pdf = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
              !pdf.isEmpty else {
            throw WolframRefusal(message: "Wolfram produced no PDF.")
        }
        return pdf
    }

    static func sympyRequest(_ plan: PlotPlan, mode: String) -> JSONValue {
        let used = plan.context.filter(\.isEnabled)
        let definitions = used.filter { $0.kind == .definition }.map { JSONValue.string($0.code) }
        let parameters = plan.parameters.map { JSONValue.string("\($0.name) :> (\($0.value))") }
        let domains = used.filter { $0.kind == .domain }.map { JSONValue.string($0.code) }
        let variables = plan.variables.map {
            JSONValue.object([
                "name": .string($0.name),
                "from": .string($0.from),
                "to": .string($0.to),
            ])
        }
        let curves = plan.curves.map { JSONValue.string($0.wolfram) }
        let labels = plan.curves.map { JSONValue.string($0.label.isEmpty ? "\($0.id)" : $0.label) }
        return .object([
            "mode": .string(mode),
            "kind": .string(plan.kind.rawValue),
            "definitions": .array(definitions),
            "parameters": .array(parameters),
            "domains": .array(domains),
            "variables": .array(variables),
            "curves": .array(curves),
            "labels": .array(labels),
            "logX": .bool(plan.logX),
            "logY": .bool(plan.logY),
        ])
    }

    static func run(_ plan: PlotPlan, with runner: SymPyRunner) async throws
        -> (image: Data, tex: [String], plotted: [String], notes: [String], standaloneScript: String, answer: SymPyRunner.Answer) {
        let answer = try await runner.run(request: sympyRequest(plan, mode: "plot"), requirePlot: true)
        guard let drawn = try? JSONValue.parse(Data(answer.text.utf8)), drawn.objectValue != nil else {
            throw QuodError("SymPy's picture couldn't be read.")
        }
        if let problem = drawn["error"]?.stringValue { throw WolframRefusal(message: problem) }
        guard let encoded = drawn["png"]?.stringValue,
              let image = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
              !image.isEmpty else {
            throw WolframRefusal(message: "SymPy drew no picture. \(answer.text.prefix(200))")
        }
        func strings(_ key: String) -> [String] { drawn[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        let standalone = drawn["standaloneScript"]?.stringValue ?? ""
        return (image, strings("tex"), strings("plotted"), strings("notes"), standalone, answer)
    }

    public static func exportPDF(_ plan: PlotPlan, with runner: SymPyRunner) async throws -> Data {
        let answer = try await runner.run(request: sympyRequest(plan, mode: "plot_pdf"), requirePlot: true)
        guard let drawn = try? JSONValue.parse(Data(answer.text.utf8)), drawn.objectValue != nil else {
            throw QuodError("SymPy's PDF couldn't be read.")
        }
        if let problem = drawn["error"]?.stringValue { throw WolframRefusal(message: problem) }
        guard let encoded = drawn["pdf"]?.stringValue,
              let pdf = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
              !pdf.isEmpty else {
            throw WolframRefusal(message: "SymPy produced no PDF.")
        }
        return pdf
    }
}

extension Engine {
    private func runPlotWithBackend(_ plan: PlotPlan, progress: @escaping @Sendable (Stage) -> Void) async throws
        -> (image: Data, tex: [String], plotted: [String], notes: [String], script: String, kernel: String, active: ActiveMathBackend) {
        let active = await resolveBackend(requirePlot: true)
        switch active {
        case .wolfram:
            progress(.plotting)
            do {
                let drawn = try await Plotter.run(plan, with: runner)
                return (drawn.image, drawn.tex, drawn.plotted, drawn.notes, try Plotter.script(plan), Self.kernelName(drawn.answer), .wolfram)
            } catch let refusal as WolframRefusal {
                throw refusal
            } catch {
                if backendPreference == .automatic, let _ = await SymPyRunner.resolvePython(requirePlot: true) {
                    progress(.plottingBackend(.sympy))
                    let drawn = try await Plotter.run(plan, with: sympyRunner)
                    let script = drawn.standaloneScript.isEmpty ? SymPyRunner.standalonePlotScript(plan) : drawn.standaloneScript
                    return (drawn.image, drawn.tex, drawn.plotted, drawn.notes, script, Self.sympyKernelName(drawn.answer, fallback: true), .sympy)
                }
                throw error
            }
        case .sympy:
            progress(.plottingBackend(.sympy))
            let drawn = try await Plotter.run(plan, with: sympyRunner)
            let script = drawn.standaloneScript.isEmpty ? SymPyRunner.standalonePlotScript(plan) : drawn.standaloneScript
            return (drawn.image, drawn.tex, drawn.plotted, drawn.notes, script, Self.sympyKernelName(drawn.answer), .sympy)
        }
    }

    public func plot(_ selection: Selection, progress: @escaping @Sendable (Stage) -> Void = { _ in }) async throws -> PlotReport {
        let start = Date()
        let paper = selection.paper
        let reading = try await read(selection, system: PlotPlanner.system, schema: PlotPlanner.schema, task: "Prepare a picture of the selection.", forCheck: false, progress: progress)
        func plan(_ answer: JSONValue, _ model: String) throws -> PlotPlan {
            try PlotPlanner.plan(from: answer, model: model, paper: paper, page: reading.page, screen: reading.screen)
        }
        var planned = try plan(reading.answer, reading.model)
        let savedGlossary = paper.flatMap { glossary?.entries(for: $0.key) } ?? []
        Self.applyUserGlossary(&planned.context, from: savedGlossary)
        let drawn: (image: Data, tex: [String], plotted: [String], notes: [String], script: String, kernel: String, active: ActiveMathBackend)
        do {
            drawn = try await runPlotWithBackend(planned, progress: progress)
        } catch let refusal as WolframRefusal {
            // The model gets one chance to put right what the math engine couldn't draw.
            var question = reading.question
            question.ask = """
            Prepare a picture of the selection. An earlier answer couldn't be drawn: \(refusal.message)
            That answer was: \(String(decoding: try reading.answer.data(), as: UTF8.self))
            Give it again, corrected. Keep what the selection says as printed.
            """
            let (answer, model) = try await client.ask(question)
            planned = try plan(answer, model)
            Self.applyUserGlossary(&planned.context, from: savedGlossary)
            drawn = try await runPlotWithBackend(planned, progress: progress)
        }
        return PlotReport(plan: planned, image: drawn.image, tex: drawn.tex, plotted: drawn.plotted, notes: drawn.notes, script: drawn.script,
                          paperTitle: paper?.title, page: reading.page, limits: reading.limits, effort: client.effort,
                          kernel: drawn.kernel, seconds: Date().timeIntervalSince(start),
                          paperKey: paper?.key, contextStatus: selection.contextStatus, backend: drawn.active)
    }

    /// Updates an existing plot report according to a natural-language or LaTeX follow-up instruction.
    public func refine(_ report: PlotReport, instruction: String, selection: Selection? = nil,
                       progress: @escaping @Sendable (Stage) -> Void = { _ in }) async throws -> PlotReport {
        let start = Date()
        let paper = selection?.paper
        let savedGlossary = (report.paperKey ?? paper?.key).flatMap { glossary?.entries(for: $0) } ?? []
        var document = ""
        var supplementalParts: [String] = []
        if let paper {
            let (text, _) = paper.excerpt(around: report.page)
            document = "The paper, \(paper.title), \(paper.pages.count) pages:\n\n\(text)"
            if let block = glossary?.promptBlock(for: paper.key, forCheck: false) {
                supplementalParts.append(block)
            }
        }
        supplementalParts.append("Current plot plan (JSON):\n\(Self.encodedPlotPlan(report.plan))")
        if !report.plotted.isEmpty {
            supplementalParts.append("Expressions Wolfram drew: \(report.plotted.joined(separator: "; "))")
        }
        if !report.notes.isEmpty {
            supplementalParts.append("Wolfram notes: \(report.notes.joined(separator: " "))")
        }

        var pictures: [(label: String, data: Data)] = []
        if let paper, paper.hasPictures, let page = report.page, let pagePic = paper.picture(ofPage: page) {
            pictures.append(("Page \(page):", pagePic))
        }
        if let image = selection?.image, let shot = Pictures.png(image) {
            pictures.append(("The selection\(report.page.map { ", from page \($0)" } ?? ""):", shot))
        }
        if let clipboardText = selection?.clipboardText, !clipboardText.isEmpty {
            supplementalParts.append("The selection (from clipboard):\n\(clipboardText)")
        }

        var question = Question(
            system: PlotPlanner.system,
            document: document,
            pictures: pictures,
            supplemental: supplementalParts.joined(separator: "\n\n"),
            ask: """
            Update the existing plot plan according to the user's follow-up instruction:
            "\(instruction)"

            Keep unchanged parts intact. You may change the plot kind, slice a variable, add comparison curves, adjust ranges or parameter values, or transform the expression as requested.
            """,
            schema: PlotPlanner.schema
        )

        func applyGrounding(_ plan: inout PlotPlan) {
            Self.preserveUserGrounding(&plan.context, from: report.plan.context)
            Self.applyUserGlossary(&plan.context, from: savedGlossary)
            for idx in plan.parameters.indices {
                let param = plan.parameters[idx]
                if let old = report.plan.parameters.first(where: { $0.name == param.name }) {
                    if old.grounding == .user && param.grounding == .notFound {
                        plan.parameters[idx].grounding = .user
                    } else if old.value != param.value && param.grounding == .notFound {
                        plan.parameters[idx].grounding = .user
                    }
                }
            }
        }

        progress(.refining(ModelProvider.label(client.model, client.effort)))
        let screen: String
        if paper == nil {
            if let image = selection?.image {
                screen = await Pictures.text(in: image, carefully: false)
            } else {
                screen = selection?.clipboardText ?? ""
            }
        } else {
            screen = ""
        }
        var (answer, model) = try await client.ask(question)
        var planned = try PlotPlanner.plan(from: answer, model: model, paper: paper, page: report.page, screen: screen)
        applyGrounding(&planned)

        let drawn: (image: Data, tex: [String], plotted: [String], notes: [String], script: String, kernel: String, active: ActiveMathBackend)
        do {
            drawn = try await runPlotWithBackend(planned, progress: progress)
        } catch let refusal as WolframRefusal {
            question.ask = """
            The updated plot couldn't be drawn: \(refusal.message)
            That answer was: \(String(decoding: try answer.data(), as: UTF8.self))
            Give it again, corrected, while keeping the user's instruction: "\(instruction)"
            """
            (answer, model) = try await client.ask(question)
            planned = try PlotPlanner.plan(from: answer, model: model, paper: paper, page: report.page, screen: screen)
            applyGrounding(&planned)
            drawn = try await runPlotWithBackend(planned, progress: progress)
        }
        return PlotReport(plan: planned, image: drawn.image, tex: drawn.tex, plotted: drawn.plotted, notes: drawn.notes, script: drawn.script,
                          paperTitle: report.paperTitle, page: report.page, limits: report.limits, effort: client.effort,
                          kernel: drawn.kernel, seconds: Date().timeIntervalSince(start),
                          paperKey: report.paperKey ?? paper?.key, contextStatus: report.contextStatus, backend: drawn.active)
    }

    static func encodedPlotPlan(_ plan: PlotPlan) -> String {
        let value: JSONValue = .object([
            "latex": .array(plan.latex.map(JSONValue.string)),
            "kind": .string(plan.kind.rawValue),
            "reason": .string(plan.reason),
            "curves": .array(plan.curves.map { .object(["wolfram": .string($0.wolfram), "label_wl": .string($0.label)]) }),
            "variables": .array(plan.variables.map { .object(["name_wl": .string($0.name), "latex": .string($0.latex), "from_wl": .string($0.from), "to_wl": .string($0.to)]) }),
            "parameters": .array(plan.parameters.map { .object(["name_wl": .string($0.name), "latex": .string($0.latex), "value_wl": .string($0.value), "why": .string($0.why), "quote": .string($0.quote)]) }),
            "context": .array(plan.context.map {
                .object([
                    "id": .string($0.id),
                    "kind": .string($0.kind.rawValue),
                    "latex": .string($0.latex),
                    "symbol_wl": .string($0.symbol),
                    "parameters": .array($0.parameters.map(JSONValue.string)),
                    "wolfram": .string($0.wolfram),
                    "quote": .string($0.quote),
                ])
            }),
            "log_x": .bool(plan.logX),
            "log_y": .bool(plan.logY),
        ])
        return (try? String(decoding: value.data(), as: UTF8.self)) ?? "{}"
    }

    /// Draws again after the user changed a value, a range or an expression. Nothing is sent to a model.
    public func replot(_ report: PlotReport) async throws -> PlotReport {
        let start = Date()
        var report = report
        let drawn = try await runPlotWithBackend(report.plan) { _ in }
        (report.image, report.tex, report.plotted, report.notes) = (drawn.image, drawn.tex, drawn.plotted, drawn.notes)
        report.script = drawn.script
        report.kernel = drawn.kernel
        report.backend = drawn.active
        report.seconds = Date().timeIntervalSince(start)
        return report
    }

    /// Exports the current plot as vector PDF using the active backend.
    public func exportPlotPDF(_ report: PlotReport) async throws -> Data {
        let target: ActiveMathBackend
        if let existing = report.backend, backendPreference == .automatic {
            target = existing
        } else {
            target = await resolveBackend(requirePlot: true)
        }
        switch target {
        case .wolfram:
            do {
                return try await Plotter.exportPDF(report.plan, with: runner)
            } catch let refusal as WolframRefusal {
                throw refusal
            } catch {
                if backendPreference == .automatic, let _ = await SymPyRunner.resolvePython(requirePlot: true) {
                    return try await Plotter.exportPDF(report.plan, with: sympyRunner)
                }
                throw error
            }
        case .sympy:
            return try await Plotter.exportPDF(report.plan, with: sympyRunner)
        }
    }
}
