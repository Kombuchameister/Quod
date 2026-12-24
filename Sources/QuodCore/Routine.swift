import Foundation

/// An assumption the model added that a result may take as given, as long as it says so: a name is real or an integer, a size is
/// positive, something divided by is not zero, a moment is finite. It is told from the form of the condition alone, never from what
/// the model says of it. Signs, ranges, equations, definitions, independence and the choice of a root are never routine.
struct Routine: Equatable {
    enum Kind: Int, CaseIterable { case real, integer, positiveInteger, nonzero, finite }
    struct Part: Equatable {
        var kind: Kind
        /// What the condition is about, as code.
        var subject: String
    }
    var parts: [Part]

    /// The routine ones among what was not found in the paper, by id.
    static func items(in context: [ContextItem], for steps: [PlannedStep]) -> [String: Routine] {
        let code = steps.map { text(of: $0, context) }.joined(separator: " ; ")
        let defined = Set(context.filter { $0.kind == .definition }.map { bare($0.symbol) })
        let sizes = sizeNames(in: code + " ; " + context.map(\.wolfram).joined(separator: " ; "))
        let divisors = denominators(in: code)
        // A step is not shown by taking it: what one claims is not routine.
        let claimed = steps.compactMap(\.claim).flatMap(conjuncts).flatMap { read($0, defined: defined, sizes: sizes, divisors: divisors) ?? [] }
        var found: [String: Routine] = [:]
        for item in context where item.kind != .definition && !item.grounding.isGrounded {
            let parts = conjuncts(item.wolfram).map { read($0, defined: defined, sizes: sizes, divisors: divisors) }
            guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { continue }
            let routine = Routine(parts: parts.flatMap { $0! })
            if !routine.parts.contains(where: claimed.contains) { found[item.id] = routine }
        }
        return found
    }

    /// Whether the step has anything to do with what the condition is about.
    func concerns(_ step: PlannedStep, _ context: [ContextItem]) -> Bool {
        var text = Self.text(of: step, context)
        // A size stands in the declaration of a matrix, not in the step.
        for part in context.filter({ $0.kind == .domain }).flatMap({ Self.conjuncts($0.wolfram) }) {
            let declared = Self.inside("Element[", part).map { Self.split($0, at: ",") } ?? []
            if declared.count == 2, Self.names(in: declared[0]).contains(where: { Checker.mentions($0, in: text) }) { text += " ; " + part }
        }
        return parts.contains { part in Self.names(in: part.subject).contains { Checker.mentions($0, in: text) } }
    }

    /// "Taking $A$ as real, which the paper does not state."
    static func sentence(_ routines: [Routine]) -> String {
        let words = [Kind.real: "real", .integer: "an integer", .positiveInteger: "a positive integer", .nonzero: "not zero", .finite: "finite"]
        var groups: [String] = []
        for kind in Kind.allCases {
            var subjects: [String] = []
            for part in routines.flatMap(\.parts) where part.kind == kind && !subjects.contains(part.subject) { subjects.append(part.subject) }
            // A size that is a positive integer is not named again as an integer.
            if kind == .integer { subjects.removeAll { subject in routines.flatMap(\.parts).contains { $0.kind == .positiveInteger && $0.subject == subject } } }
            if !subjects.isEmpty { groups.append(listed(subjects.map { "$\(tex($0))$" }) + " as " + words[kind]!) }
        }
        return groups.isEmpty ? "" : "Taking " + listed(groups) + ", which the paper does not state."
    }

    private static func listed(_ items: [String]) -> String {
        items.count < 2 ? items.joined() : items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    /// The step, the equations it is checked with, and the definitions that go into them.
    static func text(of step: PlannedStep, _ context: [ContextItem]) -> String {
        var text = ([step.left, step.right, step.claim ?? ""] + context.filter { step.equations.contains($0.id) }.map(\.wolfram)).joined(separator: " ; ")
        var left = context.filter { $0.kind == .definition }
        while let at = left.firstIndex(where: { Checker.mentions($0.symbol, in: text) || step.uses.contains($0.id) }) {
            text += " ; " + left.remove(at: at).wolfram
        }
        return text
    }

    private static func bare(_ code: String) -> String { code.filter { !$0.isWhitespace } }

    /// The pieces between a separator that stands outside all brackets.
    static func split(_ code: String, at separator: String) -> [String] {
        var depth = 0, pieces = [""], rest = Substring(code)
        while let character = rest.first {
            if "([{".contains(character) { depth += 1 } else if ")]}".contains(character) { depth -= 1 }
            if depth == 0, rest.hasPrefix(separator) {
                pieces.append("")
                rest = rest.dropFirst(separator.count)
            } else {
                pieces[pieces.count - 1].append(character)
                rest = rest.dropFirst()
            }
        }
        return pieces.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// What stands inside the bracket that ends `opening`, as in "Element[", where the code begins with it and that very bracket is closed
    /// by the last character. So (a) + (b) isn't taken for one bracket, nor f[x] f[y] for one call.
    static func inside(_ opening: String, _ code: String) -> String? {
        let code = code.trimmingCharacters(in: .whitespaces)
        guard code.hasPrefix(opening), code.count > opening.count else { return nil }
        var depth = 1
        let rest = code.dropFirst(opening.count)
        for at in rest.indices {
            if "([{".contains(rest[at]) { depth += 1 } else if ")]}".contains(rest[at]) { depth -= 1 }
            if depth == 0 { return rest.index(after: at) == rest.endIndex ? String(rest[..<at]) : nil }
        }
        return nil
    }

    static func conjuncts(_ code: String) -> [String] {
        let code = code.trimmingCharacters(in: .whitespaces)
        if let all = inside("And[", code) { return split(all, at: ",").flatMap(conjuncts) }
        if let all = inside("(", code) { return conjuncts(all) }
        let parts = split(code, at: "&&")
        return parts.count == 1 ? parts : parts.flatMap(conjuncts)
    }

    /// One condition, or nil where it says more than a routine one does.
    private static func read(_ code: String, defined: Set<String>, sizes: Set<String>, divisors: Set<String>) -> [Part]? {
        // A name that stands for something is not free to be real or positive: that would say something of what it stands for.
        func free(_ name: String) -> Bool { Checker.isName(name) && !defined.contains(bare(name)) }
        if let element = inside("Element[", code) {
            let arguments = split(element, at: ",")
            guard arguments.count == 2 else { return nil }
            var subject = arguments[0]
            subject = inside("{", subject) ?? subject
            subject = inside("Alternatives[", subject) ?? subject
            let names = split(subject, at: ",").flatMap { split($0, at: "|") }
            guard !names.isEmpty, names.allSatisfy(free) else { return nil }
            switch arguments[1] {
            case "Reals": return names.map { Part(kind: .real, subject: $0) }
            case "Integers": return names.map { Part(kind: .integer, subject: $0) }
            case "PositiveIntegers": return names.allSatisfy { sizes.contains(bare($0)) } ? names.map { Part(kind: .positiveInteger, subject: $0) } : nil
            default: return nil
            }
        }
        for (operation, one, other) in [(">=", "1", nil), (">", "0", nil), ("<=", nil, "1"), ("<", nil, "0")] as [(String, String?, String?)] {
            let sides = split(code, at: operation)
            guard sides.count == 2 else { continue }
            if let bound = one, sides[1] == bound, free(sides[0]), sizes.contains(bare(sides[0])) { return [Part(kind: .positiveInteger, subject: sides[0])] }
            if let bound = other, sides[0] == bound, free(sides[1]), sizes.contains(bare(sides[1])) { return [Part(kind: .positiveInteger, subject: sides[1])] }
            break
        }
        let finite = split(code, at: "<")
        if finite.count == 2, finite[1] == "Infinity" {
            let moment = inside("Abs[", finite[0]) ?? finite[0]
            return (inside("Expectation[", moment) ?? inside("Variance[", moment)) != nil ? [Part(kind: .finite, subject: finite[0])] : nil
        }
        var sides = split(code, at: "!=")
        if sides.count == 1 { sides = split(code, at: #"\[NotEqual]"#) }
        if let unequal = inside("Unequal[", code) { sides = split(unequal, at: ",") }
        if sides.count == 2, let at = sides.firstIndex(of: "0"), divisors.contains(bare(sides[1 - at])) { return [Part(kind: .nonzero, subject: sides[1 - at])] }
        return nil
    }

    /// Names that count something: the size of a matrix, vector or array, or where a sum or product ends.
    private static func sizeNames(in code: String) -> Set<String> {
        let code = bare(code)
        var found = Set<String>()
        let patterns = [#"Matrices\[\{([^{}\[\],]+),([^{}\[\],]+)\}"#, #"(?:Vectors|IdentityMatrix)\[([^{}\[\],]+)[\],]"#,
                        #"Array\[[^{}\[\],]+,([^{}\[\],]+)\]"#]
        for pattern in patterns {
            let expression = try! NSRegularExpression(pattern: pattern)
            for match in expression.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                for group in 1..<match.numberOfRanges { if let range = Range(match.range(at: group), in: code) { found.insert(String(code[range])) } }
            }
        }
        for head in ["Sum[", "Product["] {
            var rest = Substring(code)
            while let at = rest.range(of: head) {
                rest = rest[at.upperBound...]
                var depth = 0, end = rest.startIndex
                while end < rest.endIndex {
                    if "([{".contains(rest[end]) { depth += 1 } else if ")]}".contains(rest[end]) { if depth == 0 { break }; depth -= 1 }
                    end = rest.index(after: end)
                }
                for range in split(String(rest[..<end]), at: ",").dropFirst().compactMap({ inside("{", $0) }) {
                    let limits = split(range, at: ",")
                    if limits.count >= 2 { found.insert(limits.count == 2 ? limits[1] : limits[2]) }
                }
            }
        }
        return found
    }

    /// What the code divides by, whole and factor by factor.
    static func denominators(in code: String) -> Set<String> {
        let characters = Array(code)
        var found = Set<String>()
        func closing(_ character: Character) -> Bool { ")]}".contains(character) }
        func opening(_ character: Character) -> Bool { "([{".contains(character) }
        /// The name, call or bracket that begins at `start`, and where it ends.
        func operand(from start: Int) -> (String, Int) {
            var at = start
            while at < characters.count, characters[at] == " " { at += 1 }
            let begin = at
            var depth = 0
            while at < characters.count {
                let character = characters[at]
                if opening(character) { depth += 1 }
                else if closing(character) { if depth == 0 { break }; depth -= 1; if depth == 0, at + 1 >= characters.count || characters[at + 1] != "[" { at += 1; break } }
                else if depth == 0, !(character.isLetter || character.isNumber || character == "\\") { break }
                at += 1
            }
            return (String(characters[begin..<at]), at)
        }
        func add(_ divisor: String) {
            var divisor = divisor.trimmingCharacters(in: .whitespaces)
            while let bare = inside("(", divisor) { divisor = bare.trimmingCharacters(in: .whitespaces) }
            guard !divisor.isEmpty else { return }
            found.insert(bare(divisor))
            // A product is not zero only where no factor is, so each factor is divided by as well. A sum is divided by only whole.
            guard split(divisor, at: "+").count == 1, split(divisor, at: "-").count == 1 else { return }
            var factors = split(divisor, at: "*").flatMap { split($0, at: " ") }.filter { !$0.isEmpty }
            if factors.count == 1 { factors = split(factors[0], at: "^"); factors = Array(factors.prefix(1)) }
            if factors.count > 1 || factors.first.map({ bare($0) != bare(divisor) }) == true { factors.forEach(add) }
        }
        for at in characters.indices {
            let next = at + 1 < characters.count ? characters[at + 1] : " "
            if characters[at] == "/", !"/.;@=:".contains(next), at == 0 || characters[at - 1] != "/" {
                add(operand(from: at + 1).0)
            }
            // A negative power divides by its base.
            if characters[at] == "^", next == "-" || next == "(" && at + 2 < characters.count && characters[at + 2] == "-" {
                var end = at
                while end > 0, characters[end - 1] == " " { end -= 1 }
                var begin = end, depth = 0
                while begin > 0 {
                    let character = characters[begin - 1]
                    if closing(character) { depth += 1 }
                    else if opening(character) { if depth == 0 { break }; depth -= 1 }
                    else if depth == 0, !(character.isLetter || character.isNumber || character == "\\") { break }
                    begin -= 1
                }
                add(String(characters[begin..<end]))
            }
        }
        return found
    }

    /// The names in a piece of code, leaving out what is built in.
    static func names(in code: String) -> [String] {
        let builtIn: Set<String> = ["Expectation", "Variance", "Abs", "Infinity", "Sqrt", "Exp", "Log", "Sin", "Cos", "Tan", "Subscript", "Pi", "E", "I"]
        let expression = try! NSRegularExpression(pattern: #"Subscript\[[^\[\]]*(?:\\\[\w+\][^\[\]]*)*\]|\\\[\w+\]|[A-Za-z][A-Za-z0-9]*"#)
        return expression.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap { Range($0.range, in: code).map { String(code[$0]) } }
            .filter { !builtIn.contains($0) }
    }

    /// A name or a moment set as maths.
    static func tex(_ code: String) -> String {
        // A product factor by factor. The signs of a sum stand between spaces, and stay as they are.
        let factors = split(code, at: "*").flatMap { split($0, at: " ") }.filter { !$0.isEmpty }
        if factors.count > 1 { return factors.map(tex).joined(separator: " ") }
        if let bracket = inside("(", code) { return "\\left(" + tex(bracket) + "\\right)" }
        if let root = inside("Sqrt[", code) { return "\\sqrt{" + tex(root) + "}" }
        if let whole = inside("Subscript[", code) {
            let arguments = split(whole, at: ",")
            if arguments.count > 1 { return tex(arguments[0]) + "_{" + arguments.dropFirst().map { tex($0.replacingOccurrences(of: "\"", with: "")) }.joined(separator: ",") + "}" }
        }
        for (head, open, close) in [("Expectation[", #"\mathbb{E}\left["#, #"\right]"#), ("Variance[", #"\operatorname{Var}\left["#, #"\right]"#),
                                    ("Abs[", #"\left|"#, #"\right|"#)] where code.hasPrefix(head) {
            // The call may be raised to a power, as in Abs[A]^2.
            let whole = split(code, at: "^")
            if whole.count == 2 { return tex(whole[0]) + "^{" + tex(whole[1]) + "}" }
            if let argument = inside(head, code) { return open + tex(argument) + close }
        }
        let powers = split(code, at: "^")
        if powers.count == 2 { return tex(powers[0]) + "^{" + tex(powers[1]) + "}" }
        if var name = inside("\\[", code) {
            if name == "HBar" { return "\\hbar" }
            if name.hasPrefix("Curly") { return "\\var" + name.dropFirst(5).lowercased() }
            let capital = name.hasPrefix("Capital")
            if capital { name.removeFirst(7) }
            if name == "Lambda" || name == "lambda" { return capital ? "\\Lambda" : "\\lambda" }
            return "\\" + (capital ? name : name.lowercased())
        }
        // A letter that Wolfram keeps for itself is written with "cap" in front.
        if code.count == 4, code.hasPrefix("cap") { return String(code.suffix(1)) }
        return code
    }
}
