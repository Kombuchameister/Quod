import Foundation

/// An equation, inequality or definition that only the selection states. No quote sets it apart from what the selection claims, so a
/// model could hand a step its own claim this way. It counts as found for a step only where the step holds with it alone, and the
/// engine gives values at which the claim is true and it is not. That is decided step by step.
struct Premise {
    /// Which of the steps that are checked.
    var step: Int
    /// What is added to the context for it, with what its item declares along with it.
    var item: ContextItem
    /// What it says, as one condition.
    var says: String

    /// The statements of an item read off the selection without a quote, and what else it says.
    static func split(_ item: ContextItem, claims: [String]) -> (stated: [String], declared: [String]) {
        guard item.grounding == .screen, item.quote.isEmpty else { return ([], [item.wolfram]) }
        if item.kind == .definition { return ([ContextItem.equation(of: item.symbol, parameters: item.parameters, as: item.wolfram)], []) }
        // Where a step claims a property, such as that something is real, a declaration can be its claim again.
        let onlyComparisons = claims.allSatisfy(compares)
        var stated: [String] = [], declared: [String] = []
        for part in Routine.conjuncts(item.wolfram) {
            if onlyComparisons && !compares(part) { declared.append(part) } else { stated += pairs(part) }
        }
        return (stated, declared)
    }

    static func compares(_ code: String) -> Bool {
        code.range(of: #"==|!=|>=|<=|(?<![-:|<])>|<(?![|>])|\b(Equal|Unequal|Less|Greater|LessEqual|GreaterEqual|Inequality)\[|\\\[(Equal|NotEqual|LessEqual|GreaterEqual)\]"#,
                   options: .regularExpression) != nil
    }

    /// a == b == c says each pair of the three.
    private static func pairs(_ code: String) -> [String] {
        let sides = Routine.split(code, at: "==")
        guard sides.count > 2 else { return [code] }
        return sides.indices.flatMap { one in sides.indices.dropFirst(one + 1).map { "\(sides[one]) == \(sides[$0])" } }
    }

    /// What the step claims, as one condition. Nothing where its claim is the equations themselves.
    static func claim(of step: PlannedStep) -> String? {
        if !step.left.isEmpty && !step.right.isEmpty { return "(\(step.left)) == (\(step.right))" }
        return step.equations.isEmpty ? step.claim : nil
    }

    /// The context without what only the selection states, the steps as they are checked with that, what was held back, and what each
    /// step can be tried with. An equation that is itself what a step claims is among "claimed": the step is checked for it, not with
    /// it, so it is neither held back from that step nor given to any other.
    static func apart(_ steps: [PlannedStep], _ grounded: [ContextItem])
        -> (context: [ContextItem], claimed: [ContextItem], steps: [PlannedStep], held: Set<String>, premises: [Premise]) {
        let claims = steps.compactMap(claim(of:))
        var context: [ContextItem] = [], stated: [(item: ContextItem, parts: [String], declared: [String])] = []
        for item in grounded {
            let (parts, declared) = split(item, claims: claims)
            if parts.isEmpty { context.append(item); continue }
            stated.append((item, parts, declared))
            // Under another id, so that no step takes what is left for the equation.
            if !declared.isEmpty { var rest = item; rest.id += " declared"; rest.wolfram = declared.joined(separator: " && "); context.append(rest) }
        }
        let held = Set(stated.map(\.item.id))
        let alone = steps.map { step -> PlannedStep in
            var step = step
            if claim(of: step) != nil { step.equations.removeAll(where: held.contains) }
            return step
        }
        var premises: [Premise] = []
        for (index, step) in steps.enumerated() where claim(of: step) != nil {
            let text = Routine.text(of: step, grounded.filter { $0.kind == .definition })
            // What the step names comes first.
            let named = Set(step.equations + step.uses)
            var tried: [Premise] = []
            for (item, parts, declared) in stated.filter({ named.contains($0.item.id) }) + stated.filter({ !named.contains($0.item.id) }) {
                for part in parts {
                    let concerns = named.contains(item.id) || (item.kind == .definition ? Checker.mentions(item.symbol, in: text)
                        : Routine.names(in: part).contains { Checker.mentions($0, in: text) })
                    guard concerns else { continue }
                    var one = item
                    // An equation that the step is solved with goes to the engine by itself, as does a definition.
                    if item.kind != .definition { one.wolfram = step.equations.contains(item.id) ? part : (declared + [part]).joined(separator: " && ") }
                    tried.append(Premise(step: index, item: one, says: part))
                }
            }
            premises += tried.prefix(4)
        }
        let own = Set(steps.filter { claim(of: $0) == nil }.flatMap(\.equations))
        return (context, grounded.filter { held.contains($0.id) && own.contains($0.id) && $0.kind != .definition }, alone, held, premises)
    }

    /// The step with this one statement, and the context to check it with.
    func trial(_ steps: [PlannedStep], _ alone: [PlannedStep], _ context: [ContextItem]) -> (step: PlannedStep, context: [ContextItem]) {
        var trial = alone[step]
        if steps[step].equations.contains(item.id) { trial.equations.append(item.id) }
        return (trial, context + [item])
    }

    /// The first answer that passes for each step: without any of them, else with one that stands apart from its claim.
    static func best(_ alone: [JSONValue], _ premises: [Premise], _ tried: [JSONValue?]) -> [JSONValue] {
        var best = alone
        for (premise, answer) in zip(premises, tried) {
            guard let answer, let tag = answer["tag"]?.stringValue, Checker.passing.contains(tag),
                  !Checker.passing.contains(best[premise.step]["tag"]?.stringValue ?? "") else { continue }
            best[premise.step] = answer
        }
        return best
    }
}
