import CoreGraphics
import Foundation

/// What the model read and proposes to check. Everything in it is shown, and the context is looked up in the paper by Quod.
public struct Plan: Sendable, Codable {
    public var latex: [String]
    public var context: [ContextItem]
    public var steps: [PlannedStep]
    public var missing: [MissingContext]
    public var model: String
    /// What the selection defines, when it claims nothing that could be checked.
    public var defines = ""
}

enum Planner {
    static let syntax = #"""
    Wolfram Language: names as the paper writes them, a Greek letter as \[Omega], a subscripted name as Subscript[\[Omega], 0] or \
    Subscript[k, "E"] with a word or letter label in quotes. Never use an underscore, and never use E, I, D, C, N, K, O or another \
    built-in name for a paper's own symbol: call it Subscript[E, "0"] only if printed so, else write capE, capD, capN and so on. \
    The imaginary unit is I and Euler's number is E or Exp. Write products with a space or *. \
    For symbolic matrices and vectors, use . (Dot) for matrix/vector multiplication, IdentityMatrix[n], Transpose, ConjugateTranspose, \
    Inverse, PseudoInverse, Tr, Det, MatrixExp, MatrixLog, MatrixPower, and KroneckerProduct. Declare matrix/vector shapes and properties \
    as context entries: domain entries such as Element[A, Matrices[{m, n}, Complexes]], Element[v, Vectors[n, Complexes]], \
    HermitianMatrixQ[H], UnitaryMatrixQ[U], SymmetricMatrixQ[S], OrthogonalMatrixQ[Q], PositiveDefiniteMatrixQ[P], \
    PositiveSemidefiniteMatrixQ[P], DiagonalMatrixQ[Dmat], or Det[A] != 0; and relation entries such as A . B == B . A. \
    For abstract non-commuting operators (e.g. ladder, position/momentum, spin, or fermionic operators), use ** (NonCommutativeMultiply) \
    and ConjugateTranspose[a], with scalar multiplication using * or a space; put commutator, anticommutator, and quadratic relations in \
    context with kind "relation" and leave step equations empty ([]), e.g. a ** ConjugateTranspose[a] - ConjugateTranspose[a] ** a == 1, \
    x ** p - p ** x == I hbar, c ** ConjugateTranspose[c] + ConjugateTranspose[c] ** c == 1, or c ** c == 0. \
    An average over randomness, printed \mathbb{E}, E[X], \langle X \rangle or an overline, is always Expectation[X] with that one \
    argument, whatever letter the paper uses. Probability[event], Variance[X] and Covariance[X, Y] are built in too. Never define them, \
    never give an average a name such as capE, and never work it out or use its rules yourself, since the program does that. \
    Say what is random with domain entries: Independent[X, Y, Z] for quantities that are \
    independent all together (Independent[{X, Y}, Z] when only the pair is independent of Z), and RandomQuantity[X] for any other random \
    quantity. When the average is an integral over a density that the paper names, as in \mathbb{E}_{q(x)}, say so with \
    RandomQuantity[x, q[x]], also when \int is printed in some places and \mathbb{E} in others. \
    Leave out independence only if nothing suggests it, and mark it "inferred" when the paper does not say it. A stated mean \
    is a relation of its own, such as Expectation[X] == \[Mu], one for each quantity. An average over a named distribution may be \
    Expectation[f, x \[Distributed] NormalDistribution[\[Mu], \[Sigma]]]. A quantum mean of an operator in a state is no such average: \
    write Tr[\[Rho] . A] or the product with the state vectors.
    """#

    static let system = #"""
    You prepare maths from a research paper to be checked by Wolfram Language. The reader selected part of a page. You transcribe \
    what it claims and collect the context it depends on; a program then runs the check. You never judge whether the maths is right, \
    and you never repair it: if a sign, factor, index or limit looks wrong, transcribe it exactly as printed. Finding errors is the \
    whole point of the check.

    You get the text of the paper by page (its prose is reliable, its maths is often scrambled), pictures of some pages, and a \
    picture of the selection. Read all maths from the pictures.

    latex: the maths in the selection, one entry per printed line, exactly as printed, without dollar signs.

    context: everything the selected maths needs and nothing more. One entry per fact:
    - kind "definition": a name that stands for something, such as \tau = R C or f(x) = x^2. symbol_wl is the name, \
      parameters its arguments (empty unless it is a function), wolfram the value. If the paper gives a relation such as \
      v^2 = T/\mu, solve it for one symbol when that is unambiguous under the stated conditions.
    - kind "domain": a condition such as m > 0 or n being an integer; wolfram is a predicate such as "m > 0" or "Element[n, Integers]".
    - kind "relation": an earlier equation the step uses that can't be written as a definition; wolfram is an equation with ==.
    - source "paper" when the paper says it, with quote and page; "selection" when the selection itself says it; "inferred" when you \
      supply it, for example because physicists would assume it. Be honest: inferred entries are welcome and are shown as such.
    - quote: the words that say it, copied character for character from the page text you were given, as garbled as they stand there, \
      with enough neighbouring words to be recognised (about 4 to 15 words). Empty for "inferred".
    - Look through the whole paper for definitions, conventions, units (such as \hbar = c = 1) and conditions on the symbols, not \
      only near the selection. Add a domain entry for every condition the paper states about a symbol you use. If a needed one isn't \
      stated, add it as "inferred" only when the step clearly relies on it. If it follows from what the paper defines, such as \
      v > 0 from v = \sqrt{T/\mu} with T, \mu > 0, give that definition and those conditions instead.
    - wolfram is always code that can be evaluated, never a description in words. What can't be written as code goes in missing.
    - The claim being checked is never context. If the selection only defines something, say so in defines.

    steps: split the selection into its separate claims.
    - A = B = C gives two steps, A to B and B to C. A list of lines gives one step for each line that follows from an earlier one.
    - left_wl and right_wl are Wolfram Language expressions that must be equal if the claim holds. Transcribe both sides directly \
      from what is printed. Leave integrals, derivatives, sums and limits as Integrate, D, Sum and Limit; don't work them out and \
      don't simplify. Never use NIntegrate, NSum or N. Never write the same expression on both sides, and never adjust one side to match the other.
    - When the selection introduces a name, as in S = \sum ..., and the paper says nothing else about it, that is no claim: leave the \
      step out, or give the name as a definition with source "selection" if other steps use it.
    - A printed formula that follows from laws, definitions and conventions the paper relies on is a claim, even when the paper presents \
      it without deriving it. List every assumption needed to derive it, each as a context entry of its own: governing equations (kind \
      "relation", with == and every derivative as D), what each quantity or function in them stands for (kind "definition"), conditions \
      on the symbols (including what must not vanish), and conventions. However many there are, leave none implicit, and never combine, rearrange, differentiate or solve \
      them, since Wolfram does that. The source of each is "paper", with a quote, only when the paper states it before the formula (a \
      later equation was got from the formula and may be wrong itself); else "inferred". Write them from your own knowledge, never by \
      working back from the formula, since that would hide an error in it. In the step, list in equations the ids of all the relations \
      needed. When the equations, with the definitions put in and derivatives taken, can be solved algebraically for the quantity the \
      formula gives, left_wl is that quantity as a plain symbol, without arguments even when it depends on parameters, and right_wl the formula, \
      and the quantity is written that way everywhere and has no definition. Only when the \
      equations differentiate the very function that the formula gives is it instead a definition with source "selection", and left_wl \
      and right_wl are empty. Wolfram can't solve for a function under an integral: give a transformed function in the form one component takes, or \
      write the transform with FourierTransform or LaplaceTransform, which Wolfram applies to derivatives. \
      Wolfram's FourierTransform turns d/dt into -I w; for the opposite sign convention give FourierParameters. Don't do any of this for a \
      name, an ansatz or a chosen form, nor for the opening of a chain that only says what its first symbol means: there, only the step \
      that follows is a claim. equations is empty for every other step.
    - When a line follows from another by an operation (differentiating, solving, multiplying through), apply that operation to the \
      earlier line on one side and transcribe the later line on the other. For "equation, hence x = ...", substitute the solution \
      into the equation and compare its two sides.
    - An inequality or other statement goes in claim_wl, with left_wl and right_wl empty.
    - is_approximation: true when the paper says or implies that terms are dropped. Then write the truncation out, for example \
      left_wl "Normal[Series[Sin[t], {t, 0, 3}]]".
    - tolerance: only for rounded numbers, the relative rounding of the printed value, such as 0.001 for 0.785; else null.
    - operation: a few words on what the step does, such as "integrate by parts".
    - uses: the ids of the context entries the step needs.
    - If a claim can't be expressed, leave both sides empty and say why in note. Else keep note empty or to one short sentence.

    missing: symbols whose meaning matters for the check and isn't given anywhere, each with its symbol in Wolfram Language and one \
    sentence on what is missing. Don't list plain variables.

    need_pages: pages whose picture you need because their maths matters and is unreadable in the text. Usually empty.

    defines: when the selection only gives something a name or a form and claims nothing, one short sentence on what it defines, with \
    steps empty; else empty.

    problem: why nothing can be checked (no maths, unreadable); else empty.

    \#(syntax)
    """#

    static func string(_ options: [String]? = nil) -> JSONValue {
        var value: [String: JSONValue] = ["type": .string("string")]
        if let options { value["enum"] = .array(options.map(JSONValue.string)) }
        return .object(value)
    }
    static func orNull(_ type: String) -> JSONValue { .object(["type": .array([.string(type), .string("null")])]) }
    static func list(_ of: JSONValue) -> JSONValue { .object(["type": .string("array"), "items": of]) }
    static func object(_ fields: [String: JSONValue]) -> JSONValue {
        .object(["type": .string("object"), "properties": .object(fields), "required": .array(fields.keys.sorted().map(JSONValue.string)), "additionalProperties": .bool(false)])
    }
    static let contextEntry = object(["id": string(), "kind": string(["definition", "domain", "relation"]), "latex": string(), "symbol_wl": string(),
                                      "parameters": list(string()), "wolfram": string(), "source": string(["paper", "selection", "inferred"]), "quote": string(), "page": orNull("integer")])

    static let schema: JSONValue = {
        let step = object(["operation": string(), "left_wl": string(), "right_wl": string(), "claim_wl": string(),
                           "uses": list(string()), "is_approximation": .object(["type": .string("boolean")]), "tolerance": orNull("number"), "note": string(), "equations": list(string())])
        let missing = object(["latex": string(), "wolfram": string(), "why": string()])
        return object(["latex": list(string()), "context": list(contextEntry), "steps": list(step), "missing": list(missing),
                       "need_pages": list(.object(["type": .string("integer")])), "defines": string(), "problem": string()])
    }()

    /// The page a quote stands on, as Quod finds it: in the paper, or without one in the text read from the screen.
    static func grounding(of quote: String, hint: Int?, paper: Paper?, screen: String) -> Grounding {
        guard !quote.isEmpty else { return .notFound }
        if let paper { return paper.page(quoting: quote, hint: hint).map { .paper(page: $0) } ?? .notFound }
        return Paper(title: "", pages: [screen]).page(quoting: quote, hint: nil) != nil ? .screen : .notFound
    }

    /// Whether code holds a description in words, which Wolfram would read as a product of names: three or more words in a row, one
    /// of them a word that only prose has, or five that are written out.
    static func isProse(_ code: String) -> Bool {
        let bare = code.replacingOccurrences(of: #""[^"]*""#, with: "\"\"", options: .regularExpression)
        let glue: Set<String> = ["a", "an", "the", "of", "over", "and", "or", "is", "are", "in", "on", "for", "with", "from", "to", "by", "that", "which", "as", "its", "all", "each", "under"]
        let expression = try! NSRegularExpression(pattern: #"(?<![\w\\\[])[A-Za-z]+(?:\s+[A-Za-z]+){2,}(?![\w\[])"#)
        let runs = expression.matches(in: bare, range: NSRange(bare.startIndex..., in: bare)).compactMap { Range($0.range, in: bare) }
            .map { bare[$0].split(whereSeparator: \.isWhitespace).map(String.init) }
        return runs.contains { words in
            let long = words.filter { $0.count >= 3 }
            return (long.count >= 2 && words.contains { glue.contains($0.lowercased()) && $0 != "a" }) || words.filter { $0.count >= 4 }.count >= 5
        }
    }

    /// The context in a model's answer, the ids of what it took from the selection itself, and what it gave only in words.
    static func context(from answer: JSONValue, paper: Paper?, page: Int?, screen: String)
        -> (items: [ContextItem], selected: Set<String>, worded: [MissingContext], ids: [String: [String]]) {
        var chosen: [Bool] = []
        var worded: [MissingContext] = []
        let items = (answer["context"]?.arrayValue ?? []).enumerated().compactMap { offset, item -> ContextItem? in
            guard let wolfram = item["wolfram"]?.text, let kind = item["kind"]?.stringValue.flatMap(ContextItem.Kind.init) else { return nil }
            let symbol = item["symbol_wl"]?.text ?? ""
            if kind == .definition, symbol.isEmpty { return nil }
            if isProse(wolfram) {
                worded.append(MissingContext(latex: bare(item["latex"]?.text ?? symbol), wolfram: symbol, why: "It was given only in words, which cannot be checked, so it was left out."))
                return nil
            }
            let quote = item["quote"]?.text ?? ""
            let source = item["source"]?.stringValue
            // What the selection says is read from the same picture as the steps, so it needs no quote to be found there.
            let found = source == "inferred" ? .notFound : source == "selection" && quote.isEmpty ? .screen
                : grounding(of: quote, hint: item["page"]?.intValue ?? page, paper: paper, screen: screen)
            chosen.append(source == "selection")
            return ContextItem(id: item["id"]?.text ?? "c\(offset + 1)", kind: kind, latex: bare(item["latex"]?.text ?? wolfram), symbol: symbol,
                               parameters: item["parameters"]?.arrayValue?.compactMap(\.text) ?? [], wolfram: wolfram, quote: quote, grounding: found)
        }
        let (distinct, ids) = ContextItem.distinct(items)
        return (distinct, Set(zip(distinct, chosen).filter(\.1).map(\.0.id)), worded, ids)
    }

    /// The plan in a model's answer, with each piece of context looked up in the paper.
    static func plan(from answer: JSONValue, model: String, paper: Paper?, page: Int?, screen: String) -> Plan {
        var (context, selected, worded, ids) = context(from: answer, paper: paper, page: page, screen: screen)
        // Numbered here, by position, so that no two steps can share a number.
        var steps = (answer["steps"]?.arrayValue ?? []).enumerated().map { offset, item in
            var step = PlannedStep(id: offset + 1, operation: item["operation"]?.text ?? "",
                        left: item["left_wl"]?.text ?? "", right: item["right_wl"]?.text ?? "", claim: item["claim_wl"]?.text,
                        uses: item["uses"]?.arrayValue?.compactMap(\.text) ?? [], isApproximation: item["is_approximation"]?.boolValue ?? false,
                        tolerance: item["tolerance"]?.doubleValue.flatMap { $0 > 0 && $0 <= 0.2 ? $0 : nil }, note: item["note"]?.text ?? "")
            step.equations = item["equations"]?.arrayValue?.compactMap(\.text) ?? []
            if [step.left, step.right, step.claim ?? ""].contains(where: isProse) {
                (step.left, step.right, step.claim, step.equations) = ("", "", nil, [])
                step.note = "The model described this step in words instead of writing it as maths, so nothing was tested."
            }
            return step
        }
        let missing = worded + (answer["missing"]?.arrayValue ?? []).compactMap { item in
            item["latex"]?.text.map { MissingContext(latex: bare($0), wolfram: item["wolfram"]?.text ?? "", why: item["why"]?.text ?? "") }
        }
        steps = steps.map { $0.pointing(to: ids, in: context) }
        setClaimsApart(&steps, &context, selected: selected)
        return Plan(latex: (answer["latex"]?.arrayValue ?? []).compactMap(\.text).map(bare), context: context, steps: steps, missing: missing, model: model,
                    defines: answer["defines"]?.text ?? "")
    }

    /// The formula being tested is never one of the things taken as given. Where the model listed it as a definition, it becomes
    /// what the step is to show; where it is a function that the equations differentiate, it has to go into them, and is marked as
    /// the claim so that it isn't listed.
    static func setClaimsApart(_ steps: inout [PlannedStep], _ context: inout [ContextItem], selected: Set<String>) {
        for index in steps.indices where !steps[index].equations.isEmpty {
            let step = steps[index]
            if !step.left.isEmpty, !step.right.isEmpty {
                context.removeAll { $0.kind == .definition && $0.symbol == step.left }
                continue
            }
            let equations = context.filter { step.equations.contains($0.id) }.map(\.wolfram)
            guard let claim = context.first(where: { $0.kind == .definition && selected.contains($0.id) }) else { continue }
            let name = NSRegularExpression.escapedPattern(for: claim.symbol)
            if equations.contains(where: { $0.range(of: "D\\[\\s*\(name)\\b|(?<![A-Za-z0-9])\(name)'", options: .regularExpression) != nil }) {
                if let at = context.firstIndex(where: { $0.id == claim.id }) { (context[at].isClaim, context[at].grounding) = (true, .user) }
                continue
            }
            (steps[index].left, steps[index].right) = (claim.symbol, claim.wolfram)
            context.removeAll { $0.id == claim.id }
            // Written elsewhere with its arguments, it is the same quantity.
            guard !claim.parameters.isEmpty else { continue }
            let arguments = claim.parameters.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "\\s*,\\s*")
            for at in context.indices {
                context[at].wolfram = context[at].wolfram.replacingOccurrences(
                    of: "(?<![A-Za-z0-9])\(name)\\[\\s*\(arguments)\\s*\\]", with: NSRegularExpression.escapedTemplate(for: claim.symbol), options: .regularExpression)
            }
        }
    }

    /// TeX without the dollar signs a model sometimes puts round it.
    static func bare(_ tex: String) -> String {
        var tex = tex.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("$$", "$$"), ("\\[", "\\]"), ("\\(", "\\)"), ("$", "$")] where tex.hasPrefix(open) && tex.hasSuffix(close) && tex.count > open.count + close.count {
            tex = String(tex.dropFirst(open.count).dropLast(close.count)).trimmingCharacters(in: .whitespaces)
        }
        return tex
    }
}
