import Foundation

/// Where a definition or assumption comes from, as Quod itself found it, not as the model claims.
public enum Grounding: Sendable, Hashable, Codable {
    /// Its quote stands in the paper on this page, counted from 1.
    case paper(page: Int)
    /// Its quote was read on screen, but there is no paper to look it up in.
    case screen
    /// The user wrote or confirmed it.
    case user
    /// The model added it, or gave a quote that isn't in the paper.
    case notFound

    public var isGrounded: Bool { self != .notFound }
}

/// Something the check takes as given: a definition to put in, or a condition or relation to assume.
public struct ContextItem: Sendable, Hashable, Identifiable, Codable {
    public enum Kind: String, Sendable, Codable { case definition, domain, relation }

    public var id: String
    public var kind: Kind
    public var latex: String
    /// For a definition: the name, its arguments if it is a function, and what it stands for. Else the condition itself.
    public var symbol: String
    public var parameters: [String]
    public var wolfram: String
    public var quote: String
    public var grounding: Grounding
    public var isEnabled = true
    /// The formula being tested, where it is a function that goes into the equations. It is never listed as given.
    public var isClaim = false

    public init(id: String, kind: Kind, latex: String, symbol: String = "", parameters: [String] = [], wolfram: String,
                quote: String = "", grounding: Grounding, isEnabled: Bool = true) {
        (self.id, self.kind, self.latex, self.symbol, self.parameters) = (id, kind, latex, symbol, parameters)
        (self.wolfram, self.quote, self.grounding, self.isEnabled) = (wolfram, quote, grounding, isEnabled)
    }

    /// The items with no id used twice, since what is known of one would be taken for the other. The first keeps its id. For each id as
    /// it was, those it stands for now.
    static func distinct(_ items: [ContextItem]) -> (items: [ContextItem], ids: [String: [String]]) {
        var taken = Set(items.map(\.id)), ids: [String: [String]] = [:], items = items
        for at in items.indices {
            let old = items[at].id
            if ids[old] != nil {
                var number = 2
                while !taken.insert("\(old)-\(number)").inserted { number += 1 }
                items[at].id = "\(old)-\(number)"
            }
            ids[old, default: []].append(items[at].id)
        }
        return (items, ids)
    }

    /// As it goes into the script.
    public var code: String {
        kind == .definition ? Self.definition(of: symbol, parameters: parameters, as: wolfram) : wolfram
    }

    /// Whether this defines an indexed quantity for every index, and `name` is that quantity at one of them: E_0 where E_n is defined.
    /// A letter that stands nowhere in `code` but in subscripts is a label, as F in E_F, and so is a text.
    func gives(_ name: String, in code: String) -> Bool {
        guard kind == .definition, let own = Routine.inside("Subscript[", symbol), let other = Routine.inside("Subscript[", name) else { return false }
        func places(_ text: String) -> [String] { Routine.split(text, at: ",").map { $0.split(separator: " ").joined() } }
        let (mine, its) = (places(own), places(other))
        guard mine.count == its.count, mine.dropFirst().contains(where: parameters.contains) else { return false }
        let loose = Set(Routine.names(in: code).filter { !$0.hasPrefix("Subscript[") })
        return zip(mine, its).enumerated().allSatisfy { at, pair in
            guard at > 0, parameters.contains(pair.0) else { return pair.0 == pair.1 }
            return !pair.1.contains("\"") && Set(Routine.names(in: pair.1)).subtracting([pair.0]).isSubset(of: loose)
        }
    }

    /// The code for a plot, which draws the quantity at the index it is written with.
    var plotted: String {
        kind == .definition ? Self.definition(of: symbol, parameters: parameters, as: wolfram, everyIndex: false) : wolfram
    }

    static func definition(of symbol: String, parameters: [String], as wolfram: String, everyIndex: Bool = true) -> String {
        let (marked, rest) = counted(symbol, parameters)
        let indexed = everyIndex ? marked : symbol
        let (names, body, function) = parts(parameters: rest, as: wolfram)
        if let function { return "\(indexed) :> \(function)" }
        return names.isEmpty ? "\(indexed) :> (\(body))" : "\(indexed) :> Function[{\(names.joined(separator: ", "))}, \(body)]"
    }

    /// The same as an equation, as in f[x] == (x^2).
    static func equation(of symbol: String, parameters: [String], as wolfram: String) -> String {
        let (names, body, _) = parts(parameters: counted(symbol, parameters).rest, as: wolfram)
        return "\(symbol)\(names.isEmpty ? "" : "[\(names.joined(separator: ", "))]") == (\(body))"
    }

    /// E_n written as a function of n: the index already stands in the name. It is marked there, as in Subscript[E, n_], since the
    /// definition holds for every index and not for n alone. The parameters that are no index are left over.
    private static func counted(_ symbol: String, _ parameters: [String]) -> (symbol: String, rest: [String]) {
        guard let inside = Routine.inside("Subscript[", symbol) else { return (symbol, parameters) }
        var places = Routine.split(inside, at: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let indices = parameters.filter { places.dropFirst().contains($0) && Checker.isName($0) && !$0.hasPrefix("Subscript[") }
        if indices.isEmpty { return (symbol, parameters) }
        for at in places.indices.dropFirst() where indices.contains(places[at]) { places[at] += "_" }
        return ("Subscript[\(places.joined(separator: ", "))]", parameters.filter { !indices.contains($0) })
    }

    /// The arguments that a definition is written with, its value for them, and that value as the Function it was given as, if it was.
    private static func parts(parameters: [String], as wolfram: String) -> (parameters: [String], body: String, function: String?) {
        // The value given as Function[{a, b}, ...] already names the arguments. In a second Function they would be asked for twice.
        if !parameters.isEmpty, let whole = Routine.inside("Function[", wolfram),
           let start = wolfram.range(of: #"^\s*Function\[\s*\{[^{}\[\]]*\}\s*,"#, options: .regularExpression),
           let open = wolfram[start].firstIndex(of: "{"), let close = wolfram[start].firstIndex(of: "}") {
            let names = wolfram[wolfram.index(after: open)..<close].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let plain = parameters.allSatisfy { Checker.isName($0) && !$0.hasPrefix("Subscript[") }
            if names.count == parameters.count, names == parameters || !plain {
                let body = Routine.split(whole, at: ",").dropFirst().joined(separator: ", ")
                return (names, body, wolfram)
            }
        }
        return (parameters, wolfram, nil)
    }
}

/// One claim to check: that two expressions are equal, or that a statement holds.
public struct PlannedStep: Sendable, Hashable, Identifiable, Codable {
    public var id: Int
    public var operation: String
    public var left: String
    public var right: String
    /// A statement such as an inequality, when it isn't an equation.
    public var claim: String?
    /// The context the step needs, by id.
    public var uses: [String]
    public var isApproximation: Bool
    /// How far apart, relative to their size, two rounded numbers may be.
    public var tolerance: Double?
    public var note: String
    /// The ids of the equations in the context that the step is checked with, any number of them. With a name on the left and a
    /// formula on the right, Wolfram solves them for the name; with neither, they must hold with the definitions put in.
    public var equations: [String] = []

    public init(id: Int, operation: String = "", left: String, right: String, claim: String? = nil,
                uses: [String] = [], isApproximation: Bool = false, tolerance: Double? = nil, note: String = "") {
        (self.id, self.operation, self.left, self.right) = (id, operation, left, right)
        (self.claim, self.uses, self.isApproximation, self.tolerance, self.note) = (claim, uses, isApproximation, tolerance, note)
    }

    /// The step with each id that several items shared standing for all of them, or among its equations for those that are equations.
    func pointing(to ids: [String: [String]], in context: [ContextItem]) -> PlannedStep {
        guard ids.values.contains(where: { $0.count > 1 }) else { return self }
        var step = self
        step.uses = uses.flatMap { ids[$0] ?? [$0] }
        step.equations = equations.flatMap { id -> [String] in
            guard let all = ids[id], all.count > 1 else { return [id] }
            let relations = all.filter { one in context.contains { $0.id == one && $0.kind == .relation } }
            return relations.isEmpty ? all : relations
        }
        return step
    }

    /// As it goes into the script. The equation comes from the context, so what runs is what is listed there.
    func code(_ context: [ContextItem]) -> String {
        let number = tolerance.map { String(format: "%.12f", $0) } ?? "None"
        if !equations.isEmpty {
            let used = equations.compactMap { id in context.first { $0.id == id && $0.isEnabled }?.code }
            guard used.count == equations.count else { return "{Hold[anEquationIsSwitchedOff], None}" }
            let list = used.joined(separator: ", ")
            return left.isEmpty || right.isEmpty ? "{Hold[\(used.joined(separator: " && "))], None, Hold[\(list)]}" : "{Hold[\(left), \(right)], \(number), Hold[\(list)]}"
        }
        if let claim { return "{Hold[\(claim)], None}" }
        return "{Hold[\(left), \(right)], \(number)}"
    }
}

/// A symbol whose meaning the model couldn't find.
public struct MissingContext: Sendable, Hashable, Codable {
    public var latex: String
    public var wolfram: String
    public var why: String
}

public enum Verdict: String, Sendable, Codable, CaseIterable {
    case wrong, needsContext, conditional, unchecked, approximate, numeric, byDefinition, verified, definition

    public var title: String {
        switch self {
        case .verified: "Verified"
        case .byDefinition: "True by Definition"
        case .definition: "Only a Definition"
        case .numeric: "Numerically Consistent"
        case .approximate: "Holds as an Approximation"
        case .conditional: "Conditional"
        case .needsContext: "Missing Context"
        case .unchecked: "Could Not Check"
        case .wrong: "Does Not Hold"
        }
    }
}

public struct StepResult: Sendable, Hashable, Identifiable, Codable {
    public var step: PlannedStep
    public var verdict: Verdict
    /// What Wolfram found, in words.
    public var finding: String
    /// The two sides as Wolfram read them, set as maths again by Wolfram.
    public var readLeft = ""
    public var readRight = ""
    /// The two sides after the definitions were put in, which is what was compared.
    public var usedLeft = ""
    public var usedRight = ""
    /// Wolfram's working with an equation: the equation with the definitions put in, and what solving it gave.
    public var worked = ""
    public var solved = ""
    /// The true-or-false statement Wolfram was asked, and what it answered: "True", "False" or "Undecided".
    public var statement = ""
    public var decided = ""
    /// Whether the statement is the listed lines as they are, or has the definitions already put in.
    public var asWritten = false
    /// The actual Wolfram Language expression evaluated for non-equation-solving steps (e.g. `FullSimplify[...]`), and its output.
    public var evaluated: String? = nil
    public var evaluatedResult: String? = nil
    /// The calls behind the verdict, in order, where the statement above doesn't settle it by itself.
    public var evidence: [Evidence]? = nil
    /// Why the program could not read this step, or an assumption it needs. Only this step is left open by that.
    public var refusal: String? = nil
    public var id: Int { step.id }
}

/// One call that was run, as it can be run again, and what it returned.
public struct Evidence: Sendable, Hashable, Codable {
    public var label: String
    public var code: String
    public var returned: String
}

public enum Checker {
    /// A statement with a line for each part: the same expression, only spaced out to be read.
    public static func laidOut(_ statement: String) -> String {
        var out = "", heads: [String] = [], word = ""
        var characters = Substring(statement)
        func newLine(_ depth: Int) { out += "\n" + String(repeating: "  ", count: depth) }
        while let character = characters.first {
            characters.removeFirst()
            out.append(character)
            switch character {
            case "[": heads.append(word); word = ""
            case "{", "(": heads.append(""); word = ""
            case "]", "}", ")": _ = heads.popLast(); word = ""
            case "," where ["With", "ForAll", "Resolve", "FullSimplify", "Assuming"].contains(heads.last ?? ""):
                characters = characters.drop { $0 == " " }
                newLine(heads.count)
                word = ""
            case "&" where characters.first == "&" && ["ForAll", "FullSimplify", "Assuming"].contains(heads.last ?? ""):
                out.append(characters.removeFirst())
                characters = characters.drop { $0 == " " }
                newLine(heads.count)
                word = ""
            default: word = character.isLetter ? word + String(character) : ""
            }
        }
        return out
    }

    /// What stands between the checker and what it was asked, in a script.
    private static let callMarker = "\n\n(* What was checked *)\n"

    /// The script for these steps under this context. It is both what runs and what the window shows.
    public static func script(steps: [PlannedStep], context: [ContextItem]) throws -> String {
        try script(asking: call(steps: steps, context: context))
    }

    private static func script(asking question: String) throws -> String {
        let core = try String(contentsOf: WolframRunner.resource("check.wl"), encoding: .utf8)
        return core.trimmingCharacters(in: .whitespacesAndNewlines) + callMarker + question
    }

    /// The part of a script that was run which differs from check to check, without the checker itself.
    public static func shownCall(_ script: String) -> String {
        if let marker = script.range(of: callMarker, options: .backwards) { return String(script[marker.upperBound...]) }
        // Results saved before the marker was written.
        if let call = script.range(of: "\n\nquodCheck[", options: .backwards) { return "quodCheck[" + script[call.upperBound...] }
        return script
    }

    /// The part of the script that differs from check to check.
    public static func call(steps: [PlannedStep], context: [ContextItem], seconds: Int? = nil) -> String {
        let used = context.filter(\.isEnabled)
        let definitions = used.filter { $0.kind == .definition }.map(\.code).joined(separator: ",\n    ")
        let assumptions = assumed(steps, used).map(\.code).joined(separator: ",\n    ")
        return """
        quodCheck[
          Hold[\(definitions)],
          Hold[\(assumptions)],
          {\(steps.map { $0.code(context) }.joined(separator: ",\n    "))}\(seconds.map { ",\n  \($0)" } ?? "")
        ]
        """
    }

    /// The assumptions proper. An equation that a step is checked with goes into that step instead.
    static func assumed(_ steps: [PlannedStep], _ used: [ContextItem]) -> [ContextItem] {
        let equations = Set(steps.flatMap(\.equations))
        return used.filter { $0.kind != .definition && !equations.contains($0.id) }
    }

    public static func run(steps: [PlannedStep], context: [ContextItem], missing: [MissingContext],
                           with runner: WolframRunner) async throws -> (results: [StepResult], answer: WolframRunner.Answer?, shown: [String: String], script: String) {
        let (context, ids) = ContextItem.distinct(context)
        let steps = steps.map { $0.pointing(to: ids, in: context) }
        let checkable = steps.filter { $0.claim != nil || (!$0.left.isEmpty && !$0.right.isEmpty) || !$0.equations.isEmpty }
        guard !checkable.isEmpty else { return (steps.map { StepResult(step: $0, verdict: .unchecked, finding: $0.note) }, nil, [:], "") }
        let enabled = context.filter(\.isEnabled)
        let routine = Routine.items(in: enabled, for: checkable)
        let grounded = enabled.filter { $0.grounding.isGrounded || routine[$0.id] != nil }
        let apart = Premise.apart(checkable, grounded)
        let ran: String
        let answer: WolframRunner.Answer
        let all: [JSONValue]
        let without: [JSONValue]?
        // What rests on something that isn't in the paper is only conditional, unless it holds without that too.
        // Both together have to end before the script is stopped at 90 seconds, or nothing at all would be known.
        // Run both passes inside a single Wolfram kernel invocation to avoid cold-starting two kernels in parallel.
        if grounded.count < enabled.count || !apart.premises.isEmpty {
            var asked = [call(steps: checkable, context: enabled, seconds: 50), call(steps: apart.steps, context: apart.context + apart.claimed, seconds: 28)]
            // Each equation that only the selection states is tried by itself, if it is not the claim again and there is still time.
            for premise in apart.premises {
                let (step, context) = premise.trial(checkable, apart.steps, apart.context)
                asked.append("""
                TimeConstrained[If[quodApart[
                  Hold[\(apart.context.filter { $0.kind == .definition }.map(\.code).joined(separator: ", "))],
                  Hold[\(apart.context.filter { $0.kind != .definition }.map(\.code).joined(separator: ", "))],
                  Hold[\(Premise.claim(of: step) ?? "")],
                  Hold[\(premise.says)]],
                  \(call(steps: [step], context: context, seconds: 8)),
                  "[null]"], Max[0.1, quodEnd - AbsoluteTime[]], "[null]"]
                """)
            }
            ran = try script(asking: "(* With everything listed, and again with only what the paper states or is routine. *)\n"
                             + "With[{quodEnd = AbsoluteTime[] + 80},\n\"[\" <> " + asked.joined(separator: " <> \",\" <> ") + " <> \"]\"]")
            answer = try await runner.run(ran)
            guard let parts = try? JSONValue.parse(Data(answer.text.utf8)).arrayValue, parts.count == asked.count,
                  let fullList = parts[0].arrayValue, fullList.count == checkable.count,
                  let groundedList = parts[1].arrayValue, groundedList.count == checkable.count else {
                throw QuodError("Wolfram's answer could not be read.")
            }
            all = fullList
            without = Premise.best(groundedList, apart.premises, parts.dropFirst(2).map { $0.arrayValue?.first })
        } else {
            ran = try script(steps: checkable, context: enabled)
            answer = try await runner.run(ran)
            all = try parse(answer.text, count: checkable.count)
            without = nil
        }
        // Each definition and assumption as Wolfram read it, found again by the code that was sent.
        var shown: [String: String] = [:]
        for (items, key) in [(enabled.filter { $0.kind == .definition }, "defsTeX"), (assumed(checkable, enabled), "assumTeX")] {
            for (item, tex) in zip(items, all[0][key]?.arrayValue ?? []) {
                // An assumption that the others already settle comes back as True, which does not say what it is.
                shown[item.code] = tex.text.map(tidy).flatMap { $0 == "\\text{True}" ? nil : $0 }
            }
        }
        var results: [Int: StepResult] = [:]
        for (index, step) in checkable.enumerated() {
            for (id, tex) in zip(step.equations, all[index]["givenTeX"]?.arrayValue ?? []) {
                if let equation = enabled.first(where: { $0.id == id }), let read = tex.text { shown[equation.code] = tidy(read) }
            }
            results[step.id] = judge(step, all[index], without: without?[index], context: enabled, missing: missing, shown: shown, routine: routine, held: apart.held)
        }
        return (steps.map { results[$0.id] ?? StepResult(step: $0, verdict: .unchecked, finding: $0.note.isEmpty ? "There is nothing here Wolfram can check." : $0.note) }, answer, shown, ran)
    }

    public static func run(steps: [PlannedStep], context: [ContextItem], missing: [MissingContext],
                           with runner: SymPyRunner) async throws -> (results: [StepResult], answer: SymPyRunner.Answer?, shown: [String: String], standaloneScript: String) {
        func unchecked(_ step: PlannedStep) -> StepResult {
            StepResult(step: step, verdict: .unchecked, finding: step.note.isEmpty ? "There is nothing here SymPy can check." : step.note)
        }
        let (context, ids) = ContextItem.distinct(context)
        let steps = steps.map { $0.pointing(to: ids, in: context) }
        let checkable = steps.filter { $0.claim != nil || (!$0.left.isEmpty && !$0.right.isEmpty) || !$0.equations.isEmpty }
        guard !checkable.isEmpty else { return (steps.map(unchecked), nil, [:], "") }
        let enabled = context.filter(\.isEnabled)
        let routine = Routine.items(in: enabled, for: checkable)
        let grounded = enabled.filter { $0.grounding.isGrounded || routine[$0.id] != nil }

        let apart = Premise.apart(checkable, grounded)
        func passJSON(_ ctx: [ContextItem], _ checked: [PlannedStep]) -> JSONValue {
            let defs = ctx.filter { $0.kind == .definition }.map { JSONValue.string($0.code) }
            let assums = assumed(checked, ctx).map { JSONValue.string($0.code) }
            let stepVals = checked.map { step -> JSONValue in
                var fields: [String: JSONValue] = [:]
                if !step.equations.isEmpty {
                    let used = step.equations.compactMap { id in ctx.first { $0.id == id && $0.isEnabled }?.code }
                    if used.count == step.equations.count {
                        fields["equations"] = .array(used.map(JSONValue.string))
                        if !step.left.isEmpty && !step.right.isEmpty {
                            fields["left"] = .string(step.left)
                            fields["right"] = .string(step.right)
                        }
                    } else {
                        fields["equations"] = .array([.string("anEquationIsSwitchedOff")])
                    }
                } else if let claim = step.claim, !claim.isEmpty {
                    fields["claim"] = .string(claim)
                } else {
                    fields["left"] = .string(step.left)
                    fields["right"] = .string(step.right)
                }
                if let tol = step.tolerance {
                    fields["tolerance"] = .number(tol)
                }
                return .object(fields)
            }
            return .object([
                "definitions": .array(defs),
                "assumptions": .array(assums),
                "steps": .array(stepVals),
            ])
        }

        let answer: SymPyRunner.Answer
        let all: [JSONValue]
        let without: [JSONValue]?
        if grounded.count < enabled.count || !apart.premises.isEmpty {
            var passes = [passJSON(enabled, checkable), passJSON(apart.context + apart.claimed, apart.steps)]
            for premise in apart.premises {
                let (step, context) = premise.trial(checkable, apart.steps, apart.context)
                guard case .object(var pass) = passJSON(context, [step]) else { continue }
                pass["apart"] = .object([
                    "definitions": .array(apart.context.filter { $0.kind == .definition }.map { .string($0.code) }),
                    "facts": .array(apart.context.filter { $0.kind != .definition }.map { .string($0.code) }),
                    "claim": .string(Premise.claim(of: step) ?? ""),
                    "premise": .string(premise.says),
                ])
                passes.append(.object(pass))
            }
            answer = try await runner.run(request: .object(["mode": .string("check"), "passes": .array(passes)]), requirePlot: false)
            guard let parts = try? JSONValue.parse(Data(answer.text.utf8)).arrayValue, parts.count == passes.count,
                  let fullList = parts[0].arrayValue, fullList.count == checkable.count,
                  let groundedList = parts[1].arrayValue, groundedList.count == checkable.count else {
                throw QuodError("SymPy's answer could not be read.")
            }
            all = fullList
            without = Premise.best(groundedList, apart.premises, parts.dropFirst(2).map { $0.arrayValue?.first })
        } else {
            var base = passJSON(enabled, checkable)
            if case .object(var dict) = base {
                dict["mode"] = .string("check")
                base = .object(dict)
            }
            answer = try await runner.run(request: base, requirePlot: false)
            guard let list = try? JSONValue.parse(Data(answer.text.utf8)).arrayValue, list.count == checkable.count else {
                throw QuodError("SymPy's answer could not be read.")
            }
            all = list
            without = nil
        }

        var shown: [String: String] = [:]
        for (items, key) in [(enabled.filter { $0.kind == .definition }, "defsTeX"), (assumed(checkable, enabled), "assumTeX")] {
            for (item, tex) in zip(items, all[0][key]?.arrayValue ?? []) {
                // An assumption that the others already settle comes back as True, which does not say what it is.
                shown[item.code] = tex.text.map(tidy).flatMap { $0 == "\\text{True}" ? nil : $0 }
            }
        }
        var results: [Int: StepResult] = [:]
        for (index, step) in checkable.enumerated() {
            for (id, tex) in zip(step.equations, all[index]["givenTeX"]?.arrayValue ?? []) {
                if let equation = enabled.first(where: { $0.id == id }), let read = tex.text { shown[equation.code] = tidy(read) }
            }
            results[step.id] = judge(step, all[index], without: without?[index], context: enabled, missing: missing, shown: shown, routine: routine, held: apart.held, backendName: "SymPy")
        }
        let script = checkable.enumerated().compactMap { index, step in
            results[step.id].map { pythonBlock($0, deciding(all[index], without: without?[index]), number: checkable.count > 1 ? index + 1 : nil) }
        }.joined(separator: "\n\n\n")
        return (steps.map { results[$0.id] ?? unchecked($0) }, answer, shown, script)
    }

    /// One step of the SymPy script: what Quod found, and code that shows the same when it is run. Where a short script shows something else,
    /// as for a condition or one of several solutions, the code is only listed. `answer` is the one that decided the step.
    static func pythonBlock(_ result: StepResult, _ answer: JSONValue, number: Int?) -> String {
        func comment(_ text: String) -> [String] {
            text.components(separatedBy: .newlines).map { $0.isEmpty ? "#" : "# " + $0 }
        }
        let code = answer["script"]?.stringValue ?? "", prints = answer["scriptPrints"]?.stringValue ?? ""
        let agrees: Bool = switch result.verdict {
        case .verified, .numeric, .approximate, .byDefinition: prints == "True"
        case .wrong, .needsContext: prints == "False"
        // It holds with everything that is listed, and what it rests on is named. A condition that was found is not in the code.
        case .conditional: prints == "True" && passing.contains(answer["tag"]?.stringValue ?? "")
        case .unchecked, .definition: false
        }
        let heading = (number.map { "Step \($0). " } ?? "") + "Quod's result: \(result.verdict.title). \(result.finding)"
        if agrees { return (comment(heading) + ["", code]).joined(separator: "\n") }
        let step = result.step
        let listed = !code.isEmpty ? code : step.claim ?? (step.left.isEmpty ? step.equations.joined(separator: "\n") : "\(step.left) == \(step.right)")
        return (comment(heading) + comment("A short script does not show this by itself, so the step is only listed here and not run.") + ["#"] + comment(listed)).joined(separator: "\n")
    }

    /// The answer that decides a step: the one without what was not found, if that passes by itself.
    static func deciding(_ all: JSONValue, without: JSONValue?) -> JSONValue {
        func passes(_ answer: JSONValue) -> Bool { passing.contains(answer["tag"]?.stringValue ?? "") }
        // A step that passes without what was not found is told by that answer alone: how it passed, and at how many points.
        // One that passes without it, and with it was only left open, passes too: more that is known takes nothing away.
        let leftOpen = ["INCONCLUSIVE", "TIMEOUT", "OUT_OF_TIME", "UNSURE_ASSUMPTIONS"].contains(all["tag"]?.stringValue ?? "")
        return without.flatMap { (passes(all) || leftOpen) && passes($0) ? $0 : nil } ?? all
    }

    static func parse(_ text: String, count: Int) throws -> [JSONValue] {
        guard let list = try? JSONValue.parse(Data(text.utf8)).arrayValue, list.count == count else {
            throw QuodError("Wolfram's answer could not be read.")
        }
        return list
    }

    static let passing: Set<String> = ["VERIFIED", "NUMERIC_OK", "BY_DEFINITION", "BY_ASSUMPTION"]

    static func judge(_ step: PlannedStep, _ all: JSONValue, without: JSONValue?, context: [ContextItem], missing: [MissingContext],
                      shown: [String: String] = [:], routine: [String: Routine]? = nil, held: Set<String> = [], backendName: String = "Wolfram") -> StepResult {
        let routine = routine ?? Routine.items(in: context, for: [step])
        func passes(_ answer: JSONValue?) -> Bool { passing.contains(answer?["tag"]?.stringValue ?? "") }
        let answer = deciding(all, without: without)
        func text(_ key: String) -> String { answer[key]?.stringValue ?? "" }
        let tag = text("tag")
        var result = StepResult(step: step, verdict: .unchecked, finding: "", readLeft: tidy(text("readLeft")), readRight: tidy(text("readRight")),
                                usedLeft: text("usedLeft"), usedRight: text("usedRight"),
                                worked: step.equations.isEmpty ? "" : tidy(text("workedTeX")), solved: tidy(text("solvedTeX")),
                                statement: text("statement"), decided: text("decided"), asWritten: answer["asWritten"]?.boolValue ?? false)
        if !text("error").isEmpty { result.refusal = text("error") }
        let evalText = text("evaluated")
        if !evalText.isEmpty { result.evaluated = evalText }
        let evalOut = text("evaluatedResult")
        if !evalOut.isEmpty { result.evaluatedResult = evalOut }
        func listed(_ answer: JSONValue?, kind: String? = nil) -> [Evidence] {
            (answer?["evidence"]?.arrayValue ?? []).compactMap { item in
                guard kind == nil || item["kind"]?.stringValue == kind, let label = item["label"]?.stringValue,
                      let code = item["code"]?.stringValue, let returned = item["returned"]?.stringValue else { return nil }
                return Evidence(label: label, code: code, returned: returned)
            }
        }
        var evidence = listed(answer)
        var rests: [ContextItem] = []
        if passes(all), let without, !passes(without) {
            // What a step claims is not what it relies on.
            let claimed = Premise.claim(of: step) == nil ? held.intersection(step.equations) : []
            let used = context.filter { ((!$0.grounding.isGrounded && routine[$0.id] == nil) || held.contains($0.id)) && !claimed.contains($0.id) }
            let named = used.filter { step.uses.contains($0.id) || step.equations.contains($0.id) }
            rests = named.isEmpty ? used : named
        }
        let point = text("at").isEmpty ? "" : "At \(shortened(text("at"))): "
        // Two values that differ only far down keep all their digits, or they would look the same.
        var (left, right) = (shortened(text("leftValue")), shortened(text("rightValue")))
        if left == right { (left, right) = (text("leftValue"), text("rightValue")) }
        let values = left.isEmpty && right.isEmpty ? point.replacingOccurrences(of: ": ", with: ".") : "\(point)left side = \(left), right side = \(right)."
        switch tag {
        case "VERIFIED":
            (result.verdict, result.finding) = (.verified, result.decided == "True" ? "\(backendName) returned True." : "Proved symbolically.")
        case "FAILS_AT":
            result.verdict = .conditional
            result.finding = text("conditionTeX").isEmpty
                ? "Solving gives the same formula, but it fails at special values that \(backendName) could not name."
                : "It holds for $\(text("conditionTeX"))$, which the context does not state. Elsewhere the equations do not fix the quantity."
        case "BY_DEFINITION":
            (result.verdict, result.finding) = (.byDefinition, "Both sides are the same once the definitions are put in, so this restates a definition.")
        case "BY_ASSUMPTION":
            (result.verdict, result.finding) = (.byDefinition, "This is itself one of the relations taken as given, so nothing was tested.")
        case "NUMERIC_OK":
            let only = text("only").isEmpty ? "" : " Only \(text("only")) values could be evaluated."
            let points = answer["points"]?.intValue ?? 1
            if step.tolerance != nil {
                (result.verdict, result.finding) = (.approximate, "The numbers agree within the rounding allowed.")
            } else {
                let domainKind = text("domainKind")
                let sizes = text("sizes")
                switch domainKind {
                case "averages":
                    (result.verdict, result.finding) = (.numeric, "Agrees in \(points) random example\(points == 1 ? "" : "s") with a few outcomes each, but was not proved.\(only)")
                case "matrices":
                    let sizeNote = sizes.isEmpty ? "" : " (\(sizes))"
                    (result.verdict, result.finding) = (.numeric, "Agrees across \(points) random matrix test\(points == 1 ? "" : "s")\(sizeNote), but was not proved.\(only)")
                case "terms":
                    let sizes = (answer["sizesTeX"]?.arrayValue ?? []).compactMap(\.text).map(tidy).filter { !$0.isEmpty }.map { "$\($0)$" }
                    let tried = sizes.isEmpty ? "" : " for " + sizes.joined(separator: sizes.contains { $0.contains(",") } ? "; " : ", ")
                    (result.verdict, result.finding) = (.numeric, "The sums were written out\(tried), with random numbers for the terms, and the two sides agreed in all \(points) tests. This was not proved.\(only)")
                case "sizes":
                    let sizes = (answer["sizesTeX"]?.arrayValue ?? []).compactMap(\.text).map(tidy).filter { !$0.isEmpty }.map { "$\($0)$" }
                    (result.verdict, result.finding) = (.numeric, "Both sides were worked out for \(sizes.joined(separator: "; ")), with random values for the rest, and agreed in all \(points) tests. This was not proved for other sizes.\(only)")
                case "unitaries":
                    let random = (answer["randomTeX"]?.arrayValue ?? []).compactMap(\.text).map { "$\(tidy($0))$" }.joined(separator: ", ")
                    (result.verdict, result.finding) = (.numeric, "The average over all unitaries \(random) was worked out exactly\(sizes.isEmpty ? "" : " for sizes \(sizes)"), with random values for the rest, "
                        + "and the two sides agreed in all \(points) tests. This was not proved for other sizes.")
                case "examples":
                    let sizes = (answer["sizesTeX"]?.arrayValue ?? []).compactMap(\.text).map(tidy).filter { !$0.isEmpty }.map { "$\($0)$" }
                    let left = answer["unsettled"]?.intValue ?? 0
                    (result.verdict, result.finding) = (.numeric, "Agrees in \(points) random example\(points == 1 ? "" : "s") that meet the assumptions"
                        + (sizes.isEmpty ? "" : " (\(sizes.joined(separator: "; ")))") + ", but was not proved."
                        + (left == 0 ? "" : " \(left) more \(left == 1 ? "was" : "were") left out, because a sum or a limit in \(left == 1 ? "it" : "them") did not settle on a value."))
                case "operators":
                    (result.verdict, result.finding) = (.numeric, "Agrees across \(points) truncated operator test\(points == 1 ? "" : "s"), but was not proved.\(only)")
                default:
                    (result.verdict, result.finding) = (.numeric, "Agrees at \(points) test point\(points == 1 ? "" : "s"), but was not proved.\(only)")
                }
            }
        case "SAMPLE":
            let names = (answer["namesTeX"]?.arrayValue ?? []).compactMap(\.text).map { "$\(tidy($0))$" }.joined(separator: ", ")
            result.verdict = .conditional
            result.finding = "Agrees in \(answer["points"]?.intValue ?? 1) random examples if the members of the sample \(names) \(answer["apart"]?.boolValue == true ? "" : "are independent of each other and ")all follow one distribution, "
                + "which the context does not state. This was not proved."
        case "CONDITIONAL", "HOLDS_IF":
            result.verdict = .conditional
            let proved = answer["conditionProved"]?.boolValue ?? true
            result.finding = "\(proved ? "Holds" : "Held at the test points") for $\(text("conditionTeX"))$, which the context does not state."
            if tag == "CONDITIONAL" { result.finding += " Otherwise it can fail. \(values)" }
        case "COUNTEREXAMPLE":
            result.verdict = .wrong
            let relation = text("relation")
            let lead: String
            if relation == "ratio" {
                let factor = text("factor")
                let factorTeX = tidy(text("factorTeX"))
                if factor == "-1" {
                    lead = "The two sides have opposite signs (differ by a factor of $-1$). "
                } else if !factorTeX.isEmpty {
                    lead = "The two sides differ by a constant factor of $\(factorTeX)$. "
                } else {
                    lead = "The two sides differ. "
                }
            } else if relation == "offset" {
                let offsetTeX = tidy(text("offsetTeX"))
                lead = !offsetTeX.isEmpty
                    ? "The two sides differ by a constant offset of $\(offsetTeX)$. "
                    : "The two sides differ. "
            } else if relation == "order" {
                lead = "The two sides differ by $\(tidy(text("termTeX")))$, which is not of the order of the remainder, $\(tidy(text("orderTeX")))$. "
            } else {
                lead = relation == "claim" ? "The statement is false. " : "The two sides differ. "
            }
            result.finding = "\(lead)\(values)"
            if !text("conditionTeX").isEmpty { result.finding += " It does hold for $\(text("conditionTeX"))$, but the stated assumptions allow other values." }
        case "FALSE":
            (result.verdict, result.finding) = (.wrong, "\(backendName) proved that this does not hold.")
        case "CONTRADICTORY":
            result.finding = "The assumptions contradict each other, so anything would pass. Nothing was checked."
        case "UNSOLVED" where result.decided == "False":
            result.finding = "\(backendName) could not solve the equations to show why."
        case "UNSURE_ASSUMPTIONS":
            (result.verdict, result.finding) = (.conditional, "Follows from the assumptions, but \(backendName) could not confirm that they can all hold at once. If they cannot, anything would pass.")
        case "NOTHING_RANDOM":
            result.finding = "The context does not say what is random in the average, so nothing was tested."
        case "UNREAD_ASSUMPTIONS":
            let unread = (answer["unreadTeX"]?.arrayValue ?? []).compactMap(\.text).map(tidy).filter { !$0.isEmpty }.map { "$\($0)$" }
            result.finding = "The two sides differ at test values, but \(backendName) could not tell whether those values satisfy "
                + (unread.isEmpty ? "every assumption" : unread.joined(separator: " and ")) + ". So nothing is shown either way."
        case "NOT_FOR_ALL":
            let names = (answer["namesTeX"]?.arrayValue ?? []).compactMap(\.text).map { "$\(tidy($0))$" }
            let chosen = (answer["withTeX"]?.arrayValue ?? []).compactMap(\.text).map { "$\(tidy($0))$" }
            result.verdict = .needsContext
            result.finding = "This does not hold for every choice of \(names.joined(separator: ", ")). "
                + (chosen.isEmpty ? "" : "With \(chosen.joined(separator: ", ")): ")
                + (text("at").isEmpty ? "" : "\(chosen.isEmpty ? "At" : "at") \(shortened(text("at"))), ") + "left side = \(left), right side = \(right). "
                + "So the step is wrong, or it relies on something that the context does not state."
        case "UNRELATED":
            let names = (answer["namesTeX"]?.arrayValue ?? []).compactMap(\.text).map { "$\(tidy($0))$" }.joined(separator: ", ")
            result.verdict = .needsContext
            result.finding = "The two sides differ in a random example, but \(names) stands for several densities here, "
                + "and the context does not say how they are related. That may be why."
        case "CIRCULAR":
            result.finding = "The definitions refer to each other in a circle. Nothing was checked."
        case "SAME_TEXT":
            result.finding = "The model wrote the same expression for both sides, so nothing was tested."
        case "OUT_OF_TIME":
            result.finding = "The steps before it used up the time for one check. Select this step by itself."
        case "TIMEOUT":
            result.finding = "\(backendName) could not evaluate the two sides in time."
        case "UNDEFINED":
            result.finding = "One side has no finite value in \(backendName), for example because an integral diverges."
        case "DELTA":
            result.finding = "A delta function is zero at every test point, so agreement there shows nothing, and \(backendName) could not prove the step."
        case "SHAPES":
            result.finding = "The two sides have different dimensions."
        case "UNSOLVED":
            result.finding = "\(backendName) could not solve the equations for the quantity, so nothing was tested."
        case "ERROR" where !text("reason").isEmpty:
            result.finding = text("reason")
        case "ERROR":
            result.finding = text("ignoredTeX").isEmpty ? "\(backendName) could not work with this step, so nothing was tested."
                : "The condition $\(tidy(text("ignoredTeX")))$ is written where \(backendName) does not use it, so the step would be tested without it. Nothing was tested."
        case "ONE_OF_SEVERAL":
            result.finding = "The equations allow more than one value for $\(result.readLeft)$, and this is only one of them. The context does not state which one is meant."
        default:
            // The engines say so where the step is of a kind that they have no method for.
            result.finding = text("reason").isEmpty ? "\(backendName) could neither prove this nor test it with numbers." : text("reason")
        }
        // Fields in n dimensions are checked for the first few n only.
        let sizes = (answer["dimensions"]?.arrayValue ?? []).compactMap(\.intValue).map(String.init)
        if !sizes.isEmpty, [.verified, .numeric].contains(result.verdict) {
            let list = sizes.count < 2 ? sizes.joined() : sizes.dropLast().joined(separator: ", ") + " and " + sizes.last!
            let end = sizes == ["1"] ? "dimension" : "dimensions"
            result.finding = result.verdict == .verified
                ? "Proved in \(list) \(end), but not for every $\(tidy(text("dimensionTeX")))$."
                : result.finding + " This was tested in \(list) \(end)."
            result.verdict = .numeric
        } else if let size = answer["dimension"]?.intValue, size > 0, [.wrong, .conditional, .needsContext].contains(result.verdict) {
            result.finding += " This is for $\(tidy(text("dimensionTeX"))) = \(size)$."
        }
        // What the average was taken over decides what it means, so it is said.
        let random = (answer["randomTeX"]?.arrayValue ?? []).compactMap(\.text).map(tidy)
let densities = (answer["densityTeX"]?.arrayValue ?? []).compactMap(\.text).map(tidy)
        if !random.isEmpty {
            result.finding += " Taken as random: " + random.map { "$\($0)$" }.joined(separator: ", ")
                + (densities.isEmpty ? "" : ", with density " + densities.map { "$\($0)$" }.joined(separator: " and ")) + ". All else is fixed."
        }
        if step.isApproximation, [.verified, .numeric, .byDefinition].contains(result.verdict) {
            result.verdict = .approximate
            result.finding = "Follows to the order kept. " + result.finding
        }
        if !rests.isEmpty {
            // What goes wrong without it, as the pass with only the paper's own words found.
            evidence += listed(without, kind: "differ").map {
                Evidence(label: "Without what Quod did not find in the paper: both sides at test values", code: $0.code, returned: $0.returned)
            }
            result.verdict = .conditional
            func named(_ items: [ContextItem]) -> String { items.map { "$\(shown[$0.code] ?? $0.latex)$" }.joined(separator: ", ") }
            let missed = rests.filter { !$0.grounding.isGrounded }, stated = rests.filter(\.grounding.isGrounded)
            if !missed.isEmpty { result.finding += " It relies on \(named(missed)), which Quod did not find in the paper." }
            if !stated.isEmpty {
                result.finding += " It relies on \(named(stated)), which only your selection states. Quod could not rule out that this is the claim in another form."
            }
        }
        // What was added as routine is part of the result, so that it can be seen without looking through the context.
        if [.verified, .numeric, .approximate, .conditional].contains(result.verdict) {
            let taken = context.compactMap { item in routine[item.id].flatMap { $0.concerns(step, context) || step.uses.contains(item.id) ? $0 : nil } }
            let sentence = Routine.sentence(taken)
            if !sentence.isEmpty { result.finding += " " + sentence }
        }
        if !evidence.isEmpty { result.evidence = evidence }
        if !step.equations.isEmpty {
            let equations = context.filter { step.equations.contains($0.id) }
            if equations.count < step.equations.count { result.finding = "An equation this step is checked with is switched off." }
            else if !step.left.isEmpty, result.verdict == .wrong {
                result.finding = (result.solved.isEmpty ? "The equations do not give this. " : "Solving the equations gives something else. ") + result.finding
            }
            if equations.count == step.equations.count {
                // A condition under which it does hold is not told as a refusal.
                if result.decided == "False", result.verdict != .conditional { result.finding = "\(backendName) returned False. " + result.finding }
                if result.decided == "Undecided" { result.finding += " \(backendName) could not decide the true-or-false statement itself." }
            }
            // A failure against equations that aren't the paper's says nothing final about the paper.
            if result.verdict == .wrong, !equations.allSatisfy(\.grounding.isGrounded) {
                result.finding += " The paper does not state every equation used, so it may use other conventions or a condition it does not spell out."
                result.verdict = .needsContext
            }
            return result
        }
        // What was taken to be a matrix or a vector from the way it is used, since the context does not say so.
        let read = (answer["readAsTeX"]?.arrayValue ?? []).map { ($0.arrayValue ?? []).compactMap(\.text).map(tidy).filter { !$0.isEmpty }.map { "$\($0)$" }.joined(separator: ", ") }
        if read.count == 2, read.contains(where: { !$0.isEmpty }), result.verdict != .unchecked {
            result.finding += " The context does not say what everything is. From its use, "
                + [read[0].isEmpty ? "" : "\(read[0]) was read as a matrix", read[1].isEmpty ? "" : "\(read[1]) was read as a vector"].filter { !$0.isEmpty }.joined(separator: " and ") + "."
        }
        // A name on the left that means nothing elsewhere is given its meaning here, as in "Z = ...".
        if result.verdict == .wrong, isName(step.left), !isConstant(step.left), !mentions(step.left, in: step.right), !context.contains(where: { mentions(step.left, in: $0.code) }),
           !context.contains(where: { $0.gives(step.left, in: ([step.right] + context.map(\.wolfram)).joined(separator: " ; ")) }) {
            result.verdict = .byDefinition
            result.evidence = nil
            result.finding = "Quod found nothing else that says what \(result.readLeft.isEmpty ? step.left : "$\(result.readLeft)$") is, so it took this as the definition. Nothing was tested."
        }
        // A paper's energy E or current I, written as the constant by mistake, is no error of the paper. A number on the right is.
        if result.verdict == .wrong, let letter = letterOfConstant(step.left), Routine.names(in: step.right).contains(where: { !isConstant($0) && !isFunction($0, in: step.right) }) {
            result.verdict = .needsContext
            result.finding = "The $\(letter)$ on the left was read as the constant, not as a quantity of the paper, and so the two sides differ. If it is a name in the paper, the step was not tested. " + result.finding
        }
        if result.verdict == .wrong {
            let expression = result.usedLeft + " " + result.usedRight + " " + step.left + " " + step.right
            let unknown = missing.filter { !$0.wolfram.isEmpty && mentions($0.wolfram, in: expression) }
            // Sides that differ by a number such as 2 are equal only where both are zero, whatever the names in them mean. A number of
            // size 1 does not count, since a = -a is how papers show that a is zero.
            let apart = answer["tag"]?.stringValue == "COUNTEREXAMPLE" && text("relation") == "ratio"
                && !["-1", "I", "-I", "Complex(0,1)", "Complex(0,-1)", "", "1"].contains(text("factor").filter { $0 != " " })
            if !unknown.isEmpty, !apart {
                result.verdict = .needsContext
                result.finding = "It does not hold as it stands, but the meaning of " + unknown.map { "$\($0.latex)$" }.joined(separator: ", ")
                    + " was not found, so that may be why. " + unknown.map(\.why).filter { !$0.isEmpty }.joined(separator: " ")
            }
        }
        return result
    }

    /// Whether this is one of Wolfram's own constants, which no paper gives a new meaning in the code: its own E is written capE.
    static func isConstant(_ code: String) -> Bool {
        ["Pi", "E", "I", "Infinity", "ComplexInfinity", "Indeterminate", "Undefined", "Degree", "GoldenRatio", "GoldenAngle", "EulerGamma", "Catalan",
         "Khinchin", "Glaisher", "MachinePrecision", "True", "False", "None", "Null", #"\[Pi]"#, #"\[ExponentialE]"#, #"\[ImaginaryI]"#,
         #"\[ImaginaryJ]"#, #"\[Infinity]"#, #"\[Degree]"#].contains(code.trimmingCharacters(in: .whitespaces))
    }

    /// The letter of a constant that papers also use as a name of their own, such as an energy E, as it is set in maths.
    static func letterOfConstant(_ code: String) -> String? {
        ["E": "E", "I": "I", "Pi": "\\pi", #"\[Pi]"#: "\\pi", #"\[ExponentialE]"#: "e", #"\[ImaginaryI]"#: "i", #"\[ImaginaryJ]"#: "j"][code.trimmingCharacters(in: .whitespaces)]
    }

    /// Whether this is only called in the code, as Sin is in Sin[2].
    private static func isFunction(_ name: String, in code: String) -> Bool {
        !mentions(name, in: code.replacingOccurrences(of: NSRegularExpression.escapedPattern(for: name) + #"\s*\["#, with: "[", options: .regularExpression))
    }

    static func isName(_ code: String) -> Bool {
        code.trimmingCharacters(in: .whitespaces).range(of: #"^(\\\[\w+\]|[A-Za-z][A-Za-z0-9]*|Subscript\[[^\[\]]*(\\\[\w+\])?[^\[\]]*\])$"#, options: .regularExpression) != nil
    }

    /// Whether `symbol` stands in `code` as a name of its own, not as part of a longer one.
    static func mentions(_ symbol: String, in code: String) -> Bool {
        let pieces = symbol.split(separator: " ").joined().map { character in
            character.isLetter || character.isNumber ? String(character) : "\\s*" + NSRegularExpression.escapedPattern(for: String(character)) + "\\s*"
        }
        return !symbol.isEmpty && code.range(of: "(?<![\\p{L}\\p{N}$])" + pieces.joined() + "(?![\\p{L}\\p{N}$])", options: .regularExpression) != nil
    }

    /// Long decimals cut to six figures, for reading.
    static func shortened(_ text: String) -> String {
        let expression = try! NSRegularExpression(pattern: #"\d+\.\d{6,}"#)
        var result = text
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: result), let value = Double(result[range]) else { continue }
            result.replaceSubrange(range, with: String(format: "%.6g", value))
        }
        return subscripted(result.replacingOccurrences(of: " -> ", with: " = ").replacingOccurrences(of: "*^", with: "e"))
    }

    /// Names such as Subscript[F, 0] written as maths, $F_{0}$, for the messages, where Wolfram's way of writing them says little.
    /// Whatever else stands in such a name is left as it is.
    static func subscripted(_ text: String) -> String {
        let expression = try! NSRegularExpression(pattern: #"Subscript\[((?:"?[\p{L}\d]+"?)(?:, "?[\p{L}\d]+"?)+)\]"#)
        var result = text
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: result), let inside = Range(match.range(at: 1), in: result) else { continue }
            let parts = result[inside].components(separatedBy: ", ").map { part in
                let plain = part.replacingOccurrences(of: "\"", with: "")
                return plain.count > 1 && !plain.allSatisfy(\.isNumber) ? "\\text{\(plain)}" : plain
            }
            result.replaceSubrange(range, with: "$\(parts[0])_{\(parts.dropFirst().joined(separator: ","))}$")
        }
        return result
    }

    /// Wolfram's TeX with its odd way of writing numbers such as 6.6*^-34 put right.
    static func tidy(_ tex: String) -> String {
        untangled(tex.replacingOccurrences(of: #"\\text\{([\d.]+)\$\\grave\{ \}\$\*\$\{\}\^\{\\wedge\}\$(-?\d+)\}"#, with: #"$1 \\times 10^{$2}"#, options: .regularExpression)
            .replacingOccurrences(of: #"(\d)\.(?=\s|\\|$)"#, with: "$1", options: .regularExpression)
            // Wolfram takes E and I for its own constants, even where they carry a subscript and are a paper's names.
            .replacingOccurrences(of: #"(?<![A-Za-z\\])e(?=\s*_)"#, with: "E", options: .regularExpression)
            .replacingOccurrences(of: #"(?<![A-Za-z\\])i(?=\s*_)"#, with: "I", options: .regularExpression)
            // The model writes capE, capC, capN, ... to avoid Wolfram's built-in names; show the paper's letter.
            .replacingOccurrences(of: #"\\text\{cap([A-Z])\}"#, with: "$1", options: .regularExpression)
            // An accent written into a name, such as \[Rho]hat, comes out as \text{$\rho $hat}, and xhat as \text{xhat}.
            .replacingOccurrences(of: #"\\text\{(?:\$(\\[A-Za-z]+) *\$|([A-Za-z]))(hat|bar|tilde|dot|vec)\}"#, with: #"\\$3{$1$2}"#, options: .regularExpression)
            .replacingOccurrences(of: #"\\text\{\$(\\[A-Za-z]+) *\$([A-Za-z0-9]+)\}"#, with: #"$1\\text{$2}"#, options: .regularExpression)
            .replacingOccurrences(of: #"\\text\{Expectation\}"#, with: #"\\mathbb{E}"#, options: .regularExpression)
            .replacingOccurrences(of: #"\\unicode\{f3d2\}"#, with: #"\\sim "#, options: .regularExpression)
            .replacingOccurrences(of: #"\\text\{RandomQuantity\}"#, with: #"\\text{Random}"#, options: .regularExpression)
            // Clean up Wolfram's TeXForm for non-commuting products and matrix exponentials.
            .replacingOccurrences(of: #"\\text\{\*\*\}"#, with: #" \\cdot "#, options: .regularExpression)
            .replacingOccurrences(of: #"\\text\{MatrixExp\}"#, with: #"\\exp"#, options: .regularExpression))
    }

    /// A name such as "Y|X" comes out of TeXForm as \text{Y$|$X}, with maths inside the text. The maths is taken out of the text, as in
    /// {\text{Y}|\text{X}}, so that no dollar signs are shown.
    private static func untangled(_ tex: String) -> String {
        guard tex.contains("$") else { return tex }
        let expression = try! NSRegularExpression(pattern: #"\\text\{((?:[^{}$]|\{\})*\$(?:[^{}]|\{[^{}]*\})*)\}"#)
        var result = tex
        for match in expression.matches(in: tex, range: NSRange(tex.startIndex..., in: tex)).reversed() {
            guard let whole = Range(match.range, in: result), let inner = Range(match.range(at: 1), in: result) else { continue }
            let parts = result[inner].split(separator: "$", omittingEmptySubsequences: false)
            guard parts.count % 2 == 1 else { continue }
            let written = parts.enumerated().map { at, part in
                at % 2 == 1 ? part.trimmingCharacters(in: .whitespaces) + (part.contains("\\") && at + 1 < parts.count && parts[at + 1].first?.isLetter == true ? " " : "")
                    : part.isEmpty ? "" : part.allSatisfy(\.isNumber) ? String(part) : "\\text{\(part)}"
            }
            result.replaceSubrange(whole, with: "{" + written.joined() + "}")
        }
        return result
    }
}

public extension Report {
    /// Formats this check report as clean Markdown suitable for notes or referee reports.
    func markdownSummary() -> String {
        var lines: [String] = []
        let sourceDesc: String
        if let title = paperTitle, !title.isEmpty {
            sourceDesc = page.map { "\(title), page \($0)" } ?? title
        } else {
            sourceDesc = "Without the paper"
        }
        lines.append("## Quod Check: \(overall.title)")
        lines.append("**Source:** \(sourceDesc)")
        lines.append("")

        if !plan.latex.isEmpty {
            lines.append("### Read As")
            lines.append("```latex")
            lines.append(contentsOf: plan.latex)
            lines.append("```")
            lines.append("")
        }

        if results.isEmpty {
            if !plan.defines.isEmpty {
                lines.append(plan.defines + " It makes no claim, so there is nothing to check.")
                lines.append("")
            }
        } else {
            lines.append("### Steps")
            for result in results {
                var heading = "- **Step \(result.id): \(result.verdict.title)**"
                if !result.step.operation.isEmpty, result.step.equations.isEmpty {
                    heading += " — \(result.step.operation)"
                }
                lines.append(heading)
                if !result.readLeft.isEmpty, result.step.equations.isEmpty || !result.step.left.isEmpty {
                    let expr = result.readRight.isEmpty ? result.readLeft : "\(result.readLeft) = \(result.readRight)"
                    lines.append("  - Expression: `\(expr)`")
                }
                if !result.finding.isEmpty {
                    lines.append("  - Finding: \(result.finding)")
                }
                if !result.solved.isEmpty {
                    lines.append("  - Solved: `\(result.readLeft) = \(result.solved)`")
                }
            }
            lines.append("")
        }

        let given = plan.context.filter { !$0.isClaim }
        if !given.isEmpty || !plan.missing.isEmpty {
            lines.append("### Taken as Given")
            for item in given {
                let badge: String = switch item.grounding {
                case .paper(let p): "Page \(p)"
                case .screen: "On Screen"
                case .user: "You"
                case .notFound: "Not in Paper"
                }
                let state = item.isEnabled ? "" : " (disabled)"
                let expr = shown[item.code] ?? item.latex
                var row = "- [\(badge)\(state)] `\(expr)`"
                if !item.quote.isEmpty, item.grounding.isGrounded, item.grounding != .user {
                    let cleaned = item.quote.replacingOccurrences(of: "\n", with: " ")
                    row += " — \"\(cleaned)\""
                }
                lines.append(row)
            }
            for item in plan.missing {
                lines.append("- [Missing] `\(item.latex)` — \(item.why)")
            }
            lines.append("")
        }

        var meta = "Read by \(ModelProvider.label(plan.model, effort))"
        if !kernel.isEmpty { meta += "; checked by \(kernel)" }
        meta += "; \(Int(seconds.rounded()))s"
        lines.append("_\(meta)_")
        return lines.joined(separator: "\n")
    }
}
