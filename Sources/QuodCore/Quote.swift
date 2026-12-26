import Foundation

/// A text as quotes are looked up in it: its letters and digits, by which a quote is found, and the signs between them, by which a
/// place that says something else is told apart. Text from a PDF loses and garbles maths, so a sign that is missing there says little.
/// One that is there and is another than the quote's says that this is not what the paper states. So does a symbol in the other case:
/// X is not x. Only words may begin with a capital in one place and not in the other.
struct QuotedText: Sendable {
    enum Sign: Hashable {
        case equal, unequal, less, greater, atMost, atLeast, farLess, farGreater, near, unlike, proportional, element, noElement, subset, arrow
        case plus, minus, plusMinus, over, times, root, bar, not, infinity, percent, point, raised, lowered
        var isRelation: Bool {
            switch self {
            case .equal, .unequal, .less, .greater, .atMost, .atLeast, .farLess, .farGreater, .near, .unlike, .proportional, .element, .noElement, .subset, .arrow: true
            default: false
            }
        }
        /// What changes a statement most, and is seldom lost by itself on a page that has it elsewhere.
        var isTelling: Bool { isRelation || [.plus, .minus, .plusMinus].contains(self) }
        var negated: Sign? {
            switch self {
            case .equal: .unequal
            case .element: .noElement
            case .less: .atLeast
            case .greater: .atMost
            case .near: .unlike
            default: nil
            }
        }
        /// Whether a page with this sign states what a quote with the other one says: more than 0 is also at least 0.
        func states(_ other: Sign) -> Bool { self == other || self == .greater && other == .atLeast || self == .less && other == .atMost }
    }

    enum Mark: Hashable {
        /// A letter is kept as its small one, and whether it is a capital.
        case letter(UInt32, isCapital: Bool), digit(UInt32), sign(Sign)
        /// Brackets and commas, which are often lost and change little by themselves, and what ends a sentence.
        case bracket, stop, other, dash
        case space
        var character: UInt32? {
            switch self {
            case .letter(let value, _), .digit(let value): value
            default: nil
            }
        }
        var isCapital: Bool { if case .letter(_, true) = self { return true }; return false }
        var isLetter: Bool { if case .letter = self { return true }; return false }
        var isDigit: Bool { if case .digit = self { return true }; return false }
        var sign: Sign? { if case .sign(let sign) = self { return sign }; return nil }
    }

    /// A run of letters or of digits, and the marks it stands for.
    struct Token: Hashable {
        var text: String
        var marks: Range<Int>
        var isNumber: Bool
        /// A number or a single letter, as in maths, not a word of the sentence.
        var isMaths: Bool { isNumber || text.count == 1 }
        /// Which of its letters are capitals.
        var capitals: [Bool]
        /// Whether it begins a sentence, or the text, and more words follow.
        var isOpening = false

        /// Whether it is a word of the sentence, whose case says nothing. A short run of letters may be a product of symbols, so only
        /// common words count there, with a capital only where a sentence begins: "At the" but not e^(At).
        var isWord: Bool {
            guard !isNumber, let first = capitals.first else { return false }
            let rest = capitals.dropFirst()
            if capitals.count >= 4 { return !rest.contains(true) || !capitals.contains(false) }
            return QuotedText.shortWords.contains(text) && !rest.contains(true) && (!first || isOpening)
        }

        /// Whether two runs with the same letters are the same word or symbol.
        func isSame(as other: Token) -> Bool { text == other.text && (capitals == other.capitals || isWord && other.isWord) }
    }

    private static let shortWords: Set<String> = [
        "an", "as", "at", "by", "if", "in", "is", "it", "no", "of", "on", "or", "so", "to", "we",
        "all", "and", "any", "are", "but", "can", "due", "for", "has", "let", "may", "not", "now", "one", "our", "set", "the", "two", "use", "via", "was", "yet",
    ]

    let marks: [Mark]
    /// The letters and digits alone, and where each stands among the marks.
    let plain: [UInt32]
    let places: [Int]
    /// The token that each of them belongs to.
    let owners: [Int]
    let tokens: [Token]
    /// The tokens that are words of three letters or more.
    let words: [Int]
    let signs: Set<Sign>

    init(_ text: String) {
        marks = Self.settled(Self.read(text))
        var (plain, places, owners, tokens): ([UInt32], [Int], [Int], [Token]) = ([], [], [], [])
        for (at, mark) in marks.enumerated() {
            guard let character = mark.character, let scalar = Unicode.Scalar(character) else { continue }
            plain.append(character)
            places.append(at)
            if let last = tokens.last, last.marks.upperBound == at, last.isNumber == mark.isDigit {
                tokens[tokens.count - 1].text.unicodeScalars.append(scalar)
                tokens[tokens.count - 1].marks = last.marks.lowerBound..<at + 1
                tokens[tokens.count - 1].capitals.append(mark.isCapital)
            } else {
                tokens.append(Token(text: String(scalar), marks: at..<at + 1, isNumber: mark.isDigit, capitals: [mark.isCapital]))
            }
            owners.append(tokens.count - 1)
        }
        for at in tokens.indices {
            let (start, end) = (tokens[at].marks.lowerBound, tokens[at].marks.upperBound)
            let before = marks[..<start].last { $0 != .space }
            tokens[at].isOpening = (before == nil || before == .stop) && end + 1 < marks.count && marks[end] == .space && marks[end + 1].isLetter
        }
        (self.plain, self.places, self.owners, self.tokens) = (plain, places, owners, tokens)
        words = tokens.indices.filter { !tokens[$0].isNumber && tokens[$0].text.count >= 3 }
        signs = Set(marks.compactMap(\.sign))
    }

    // MARK: Reading

    private static let signOf: [Unicode.Scalar: Sign] = {
        var table: [Unicode.Scalar: Sign] = [:]
        for (characters, sign) in [("=≡≔≜", Sign.equal), ("≠≢", .unequal), ("<", .less), (">", .greater), ("≤⩽≦", .atMost), ("≥⩾≧", .atLeast), ("≪", .farLess), ("≫", .farGreater),
                                   ("≈≃≅∼", .near), ("≉≄≇≁", .unlike), ("∝", .proportional), ("∈∊", .element), ("∉", .noElement), ("⊂⊆", .subset), ("→⟶⇒⟹↦", .arrow),
                                   ("+", .plus), ("−", .minus), ("±", .plusMinus), ("∓", .plusMinus), ("/⁄∕÷", .over), ("·×⋅", .times), ("√", .root), ("|∣∥‖", .bar), ("¬", .not),
                                   ("∞", .infinity), ("%", .percent), ("^", .raised), ("_", .lowered)] {
            for scalar in characters.unicodeScalars { table[scalar] = sign }
        }
        return table
    }()

    private static func read(_ text: String) -> [Mark] {
        var marks: [Mark] = []
        var strikesNext = false
        let scalars = Array(text.unicodeScalars)
        /// Written with a stroke through it, which a PDF may store before the sign or after it.
        func add(_ sign: Sign) {
            marks.append(.sign(strikesNext ? sign.negated ?? sign : sign))
            strikesNext = false
        }
        var at = 0
        while at < scalars.count {
            let scalar = scalars[at], next = at + 1 < scalars.count ? scalars[at + 1] : " "
            at += 1
            switch scalar {
            case "\u{338}", "\u{337}":
                if case .sign(let sign)? = marks.last, let negated = sign.negated { marks[marks.count - 1] = .sign(negated) } else { strikesNext = true }
                continue
            case "<" where next == "=", "<" where next == "<", ">" where next == "=", ">" where next == ">", "!" where next == "=", "=" where next == "=", "=" where next == ">", "-" where next == ">":
                switch (scalar, next) {
                case ("<", "="): add(.atMost)
                case ("<", _): add(.farLess)
                case (">", "="): add(.atLeast)
                case (">", _): add(.farGreater)
                case ("!", _): add(.unequal)
                case (_, ">"): add(.arrow)
                default: add(.equal)
                }
                at += 1
                continue
            // Older PDFs made with TeX store the stroke of ≠ as a 6.
            case "6" where next == "=" && marks.last == .space:
                add(.unequal)
                at += 1
                continue
            default: break
            }
            if let sign = signOf[scalar] { add(sign); continue }
            if "-‐‑–—﹣－".unicodeScalars.contains(scalar) { marks.append(scalar == "—" ? .other : .dash); continue }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { if marks.last != .space { marks.append(.space) }; continue }
            if "()[]{}⟨⟩".unicodeScalars.contains(scalar) { marks.append(.bracket); continue }
            // A digit or sign written above or below the line, as in x² and 10⁻⁵.
            let isRaised = "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻ⁿⁱ".unicodeScalars.contains(scalar), isLowered = (0x2080...0x208E).contains(scalar.value)
            if isRaised || isLowered, marks.last?.isDigit != true || !wasMoved(scalars, before: at - 1) { marks.append(.sign(isRaised ? .raised : .lowered)) }
            // Accents are left out: a PDF often stores the hats of a line of maths apart from their letters, in an order of its own.
            for part in String(scalar).decomposedStringWithCompatibilityMapping.unicodeScalars {
                if (0x02B0...0x036F).contains(part.value) || (0x20D0...0x20FF).contains(part.value) { continue }
                if CharacterSet.decimalDigits.contains(part) { marks.append(.digit(part.value)) }
                else if CharacterSet.alphanumerics.contains(part) {
                    let small = String(part).lowercased().unicodeScalars.first ?? part
                    marks.append(.letter(small.value, isCapital: small != part))
                }
                else if let sign = signOf[part] { add(sign) }
                else if ".;:!?".unicodeScalars.contains(part) { marks.append(.stop) }
                else if part == " " { continue }
                else { marks.append(.other) }
            }
        }
        return marks
    }

    private static func wasMoved(_ scalars: [Unicode.Scalar], before at: Int) -> Bool {
        at > 0 && ("⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻".unicodeScalars.contains(scalars[at - 1]) || (0x2080...0x208E).contains(scalars[at - 1].value))
    }

    private static let functions: Set<String> = ["sin", "cos", "tan", "exp", "log", "ln", "sinh", "cosh", "tanh", "tr", "det", "max", "min", "arg", "sup", "inf", "lim", "sqrt", "re", "im"]

    /// Says which dashes are minus signs and which only join or part words, and which stops are decimal points.
    private static func settled(_ marks: [Mark]) -> [Mark] {
        var out = marks
        func run(from start: Int, by step: Int) -> String {
            var (at, text) = (start, "")
            while marks.indices.contains(at), marks[at].isLetter, let value = marks[at].character, let scalar = Unicode.Scalar(value) {
                text.unicodeScalars.append(scalar)
                at += step
            }
            return step < 0 ? String(text.reversed()) : text
        }
        for at in marks.indices {
            if marks[at] == .stop, at > 0, at + 1 < marks.count, marks[at - 1].isDigit, marks[at + 1].isDigit { out[at] = .sign(.point) }
            guard marks[at] == .dash else { continue }
            let apart = at + 1 < marks.count && marks[at + 1] == .space
            let next = apart ? at + 2 : at + 1
            guard marks.indices.contains(next) else { out[at] = .other; continue }
            let (before, after) = (run(from: at - 1, by: -1), run(from: next, by: 1))
            let joins = after.count >= 3 && !functions.contains(after)      // non-negative, n-dimensional, a dash in a sentence
                || before.count >= 3 && !functions.contains(before)         // type-a, Theorem-1, stiff-\nness
                || before.count == 2 && apart && !after.isEmpty             // as-\nis
            out[at] = joins ? .other : .sign(.minus)
        }
        return out
    }

    // MARK: Looking up

    /// Whether the quote stands here letter by letter, whatever the spacing, and with the same signs as far as they can be read.
    func states(_ quote: QuotedText) -> Bool { occurrences(of: quote.plain).contains { !differs(quote, from: $0) } }

    /// Whether nearly all words of a longer quote stand here together, and no sign, number or "not" between them says something else.
    func nearlyStates(_ quote: QuotedText) -> Bool {
        guard quote.words.count >= 5, words.count >= quote.words.count else { return false }
        let target = Set(quote.words.map { quote.tokens[$0].text })
        return Paper.spans(of: target, in: words.map { tokens[$0].text }, within: quote.words.count + 3).contains { !differs(quote, around: $0) }
    }

    private func occurrences(of wanted: [UInt32]) -> [Int] {
        guard let first = wanted.first, plain.count >= wanted.count else { return [] }
        return (0...plain.count - wanted.count).filter { start in
            plain[start] == first && plain[start..<start + wanted.count].elementsEqual(wanted)
        }
    }

    /// Whether what stands from here on has the quote's letters but says something else.
    private func differs(_ quote: QuotedText, from start: Int) -> Bool {
        let end = start + quote.plain.count
        let isOtherSymbol = quote.plain.indices.contains { at in
            quote.marks[quote.places[at]].isCapital != marks[places[start + at]].isCapital
                && !(quote.tokens[quote.owners[at]].isWord && tokens[owners[start + at]].isWord)
        }
        return isOtherSymbol || parts(quote, quote.places[0]...quote.places[quote.places.count - 1], places[start]...places[end - 1])
            || outside(quote, places[start], places[end - 1])
    }

    /// The signs between the same letters, one gap after the other.
    private func parts(_ quote: QuotedText, _ quoted: ClosedRange<Int>, _ here: ClosedRange<Int>) -> Bool {
        var (one, other) = (quoted.lowerBound, here.lowerBound)
        while true {
            let (first, second) = (quote.gap(after: one, to: quoted.upperBound), gap(after: other, to: here.upperBound))
            if disagree(first.marks, second.marks, betweenDigits: marks[other].isDigit && second.next.map { marks[$0].isDigit } == true) { return true }
            guard let next = first.next, let following = second.next else { return false }
            (one, other) = (next, following)
        }
    }

    /// The marks between a letter or digit and the next one, with that one's place.
    private func gap(after at: Int, to end: Int) -> (marks: ArraySlice<Mark>, next: Int?) {
        guard at < end else { return ([], nil) }
        let next = marks[(at + 1)...end].firstIndex { $0.character != nil }
        return (marks[(at + 1)..<(next ?? end + 1)], next)
    }

    /// Whether the marks in one gap say something else than the quote's in the same gap.
    private func disagree(_ quoted: ArraySlice<Mark>, _ here: ArraySlice<Mark>, betweenDigits: Bool) -> Bool {
        // 10^5 often comes out as 105, but the other way round nothing was lost.
        if quoted.isEmpty, betweenDigits, here.contains(.sign(.raised)) { return true }
        let (quoted, signs) = (quoted.compactMap(\.sign), here.compactMap(\.sign))
        if quoted.contains(.raised) && signs.contains(.lowered) && !quoted.contains(.lowered) || quoted.contains(.lowered) && signs.contains(.raised) && !quoted.contains(.raised) { return true }
        // 1.5 is not 15, but may be read as 1 5.
        if signs.contains(.point) != quoted.contains(.point), signs.contains(.point) || here.isEmpty { return true }
        let ignored: Set<Sign> = [.raised, .lowered, .point, .times]
        return Self.unlike(quoted.filter { !ignored.contains($0) }, signs.filter { !ignored.contains($0) }, elsewhere: self.signs)
    }

    /// Whether the signs of the page say something else than the quote's.
    private static func unlike(_ quoted: [Sign], _ here: [Sign], elsewhere: Set<Sign>) -> Bool {
        var (missing, left) = ([Sign](), here)
        for sign in quoted {
            if let at = left.firstIndex(of: sign) ?? left.firstIndex(where: { $0.states(sign) }) { left.remove(at: at) } else { missing.append(sign) }
        }
        // What the page has and the quote leaves out was there to be read.
        if !left.isEmpty { return true }
        // What the page does not have may be lost. It is not where the signs around it came through, or the page shows it elsewhere.
        return missing.contains { $0.isTelling && (!here.isEmpty || elsewhere.contains($0)) }
    }

    private static let negations: Set<String> = ["not", "never", "cannot", "nor", "neither", "unless", "except"]
    private static let negatingPrefixes: Set<String> = ["non", "un", "in", "im", "ir", "il", "dis"]
    /// Words that maths is found glued to where a PDF lost the spaces, as in "wherex>0".
    private static let joining: Set<String> = ["where", "let", "if", "that", "assume", "with", "for", "and", "when", "then", "is", "in", "or", "all", "so", "are", "by", "as"]

    /// Whether what stands right before or after the place changes what is quoted: -x > 0, x > 0.5, not x > 0.
    private func outside(_ quote: QuotedText, _ start: Int, _ end: Int) -> Bool {
        guard let first = quote.tokens.first, let last = quote.tokens.last else { return false }
        let arithmetic: Set<Sign> = [.minus, .plus, .plusMinus, .over, .root, .bar, .not, .raised, .lowered]
        let (own, ownAfter) = (Set(quote.marks[..<first.marks.lowerBound].compactMap(\.sign)), Set(quote.marks[last.marks.upperBound...].compactMap(\.sign)))
        // Before it.
        if start > 0 {
            let before = marks[start - 1]
            // The place may begin inside a word of the page.
            let word = tokens.first { $0.marks.contains(start) }.map { marks[$0.marks.lowerBound..<start] } ?? []
            let inside = String(String.UnicodeScalarView(word.compactMap { $0.character.flatMap(Unicode.Scalar.init) }))
            if before.isDigit, first.isNumber || first.isMaths { return true }
            if before.isLetter, !first.isNumber {
                if Self.negatingPrefixes.contains(inside) { return true }
                if first.isMaths, !Self.joining.contains(where: inside.hasSuffix) { return true }
            }
            if before == .sign(.point), first.isNumber { return true }
            if first.isMaths, let sign = marks[..<start].last(where: { $0 != .space })?.sign, arithmetic.contains(sign), !own.contains(sign) { return true }
            // "non-negative" is not "negative".
            if before == .other, start > 1, let joined = tokens.last(where: { $0.marks.upperBound == start - 1 }), Self.negatingPrefixes.contains(joined.text) { return true }
        }
        let earlier = wordsBeside(start, by: -1, atMost: 3)
        if earlier.contains(where: Self.negations.contains) || earlier.first == "no" { return true }
        // "do n't" and "don't" come apart at the apostrophe.
        if zip(earlier, earlier.dropFirst()).contains(where: { $0 == "t" && $1.hasSuffix("n") }) { return true }
        // After it.
        if end + 1 < marks.count {
            let after = marks[end + 1]
            if last.isNumber, after.isDigit || after == .sign(.point) { return true }
            if last.isMaths, after.isLetter || after.isDigit {
                let rest = tokens.first { $0.marks.contains(end + 1) }.map { token in
                    String(String.UnicodeScalarView(marks[(end + 1)..<token.marks.upperBound].compactMap { $0.character.flatMap(Unicode.Scalar.init) }))
                } ?? ""
                if !Self.joining.contains(where: rest.hasPrefix) { return true }
            }
            if last.isMaths, let sign = marks[(end + 1)...].first(where: { $0 != .space })?.sign,
               [.minus, .plus, .plusMinus, .over, .times, .raised, .lowered, .percent].contains(sign), !ownAfter.contains(sign) { return true }
        }
        let later = wordsBeside(end, by: 1, atMost: 2)
        return later.contains { Self.negations.subtracting(["unless", "except"]).contains($0) || $0 == "false" || $0 == "fails" }
    }

    /// The words next to a place in the same sentence, nearest first.
    private func wordsBeside(_ place: Int, by step: Int, atMost count: Int) -> [String] {
        guard let own = tokens.firstIndex(where: { $0.marks.contains(place) }) else { return [] }
        var (at, found) = (own + step, [String]())
        var edge = step < 0 ? tokens[own].marks.lowerBound : tokens[own].marks.upperBound
        while tokens.indices.contains(at), found.count < count {
            let token = tokens[at]
            let between = step < 0 ? marks[token.marks.upperBound..<edge] : marks[edge..<token.marks.lowerBound]
            if between.contains(where: { $0 == .stop || $0 == .bracket }) { break }
            found.append(token.text)
            edge = step < 0 ? token.marks.lowerBound : token.marks.upperBound
            at += step
        }
        return found
    }

    // MARK: Word by word

    private static let opposites: [Set<String>] = [
        ["positive", "negative"], ["even", "odd"], ["real", "complex"], ["real", "imaginary"], ["increasing", "decreasing"], ["increases", "decreases"], ["less", "greater"], ["smaller", "larger"],
        ["smaller", "greater"], ["below", "above"], ["minimum", "maximum"], ["minimal", "maximal"], ["convex", "concave"], ["finite", "infinite"], ["symmetric", "antisymmetric"], ["true", "false"],
        ["always", "never"], ["with", "without"], ["repulsive", "attractive"], ["bosonic", "fermionic"], ["bosons", "fermions"], ["commute", "anticommute"], ["commutes", "anticommutes"],
        ["dependent", "independent"], ["lower", "upper"], ["weak", "strong"], ["small", "large"], ["zero", "nonzero"], ["all", "some"], ["all", "none"], ["left", "right"],
    ]

    static func areOpposite(_ one: String, _ other: String) -> Bool {
        if opposites.contains([one, other]) { return true }
        let (short, long) = one.count < other.count ? (one, other) : (other, one)
        return short.count >= 4 && long.hasSuffix(short) && negatingPrefixes.contains(String(long.dropLast(short.count)))
    }

    /// Whether the words around here, which are nearly all the quote's, leave something out or put something in that changes it.
    private func differs(_ quote: QuotedText, around span: Range<Int>) -> Bool {
        let slack = 6
        let here = Array(tokens[max(0, words[span.lowerBound] - slack)..<min(tokens.count, words[span.upperBound - 1] + 1 + slack)])
        let pairs = Self.aligned(quote.tokens, here)
        guard let first = pairs.first, let last = pairs.last else { return true }
        func stretch(_ text: QuotedText, _ tokens: ArraySlice<Token>, _ marks: Range<Int>) -> (tokens: [Token], marks: ArraySlice<Mark>) { (Array(tokens), text.marks[marks]) }
        for (one, next) in zip(pairs, pairs.dropFirst()) {
            let quoted = stretch(quote, quote.tokens[(one.quoted + 1)..<next.quoted], quote.tokens[one.quoted].marks.upperBound..<quote.tokens[next.quoted].marks.lowerBound)
            let found = stretch(self, here[(one.here + 1)..<next.here], here[one.here].marks.upperBound..<here[next.here].marks.lowerBound)
            if disagree(quoted, found) { return true }
        }
        // What the quote has before the first word and after the last one that were found stands beside as many words here.
        if first.quoted > 0 {
            let from = max(0, first.here - first.quoted)
            let quoted = stretch(quote, quote.tokens[..<first.quoted], 0..<quote.tokens[first.quoted].marks.lowerBound)
            if from < first.here, disagree(quoted, stretch(self, here[from..<first.here], here[from].marks.lowerBound..<here[first.here].marks.lowerBound)) { return true }
        }
        if last.quoted + 1 < quote.tokens.count {
            let to = min(here.count, last.here + quote.tokens.count - last.quoted)
            let quoted = stretch(quote, quote.tokens[(last.quoted + 1)...], quote.tokens[last.quoted].marks.upperBound..<quote.marks.count)
            if last.here + 1 < to, disagree(quoted, stretch(self, here[(last.here + 1)..<to], here[last.here].marks.upperBound..<here[to - 1].marks.upperBound)) { return true }
        }
        let start = first.quoted == 0 ? here[first.here].marks.lowerBound : nil, end = last.quoted + 1 == quote.tokens.count ? here[last.here].marks.upperBound - 1 : nil
        if let start, let end { return outside(quote, start, end) }
        return false
    }

    /// Whether what stands between two words that were found says something else here than in the quote. Where the letters are not the
    /// same, maths may only be garbled, so a sign or number counts only against another one in its place.
    private func disagree(_ quoted: (tokens: [Token], marks: ArraySlice<Mark>), _ here: (tokens: [Token], marks: ArraySlice<Mark>)) -> Bool {
        let (one, other) = (Array(quoted.marks), Array(here.marks))
        let (letters, others) = (one.compactMap(\.character), other.compactMap(\.character))
        if letters == others {
            func cases(_ tokens: [Token]) -> [(isCapital: Bool, isWord: Bool)] { tokens.flatMap { token in token.capitals.map { ($0, token.isWord) } } }
            if zip(cases(quoted.tokens), cases(here.tokens)).contains(where: { $0.isCapital != $1.isCapital && !($0.isWord && $1.isWord) }) { return true }
            // Gap by gap, those at both ends too.
            func gaps(_ marks: [Mark]) -> [ArraySlice<Mark>] { marks.split(omittingEmptySubsequences: false) { $0.character != nil } }
            let characters = other.filter { $0.character != nil }
            return zip(gaps(one), gaps(other)).enumerated().contains { at, pair in
                disagree(pair.0, pair.1, betweenDigits: at > 0 && at < characters.count && characters[at - 1].isDigit && characters[at].isDigit)
            }
        }
        let refusing = Self.negations.union(["no", "non", "without"])
        func refusals(_ tokens: [Token]) -> [String] { tokens.map(\.text).filter(refusing.contains).sorted() }
        if refusals(quoted.tokens) != refusals(here.tokens) { return true }
        func words(_ tokens: [Token]) -> [String] { tokens.filter { !$0.isNumber && $0.text.count >= 3 }.map(\.text) }
        if words(quoted.tokens).contains(where: { word in words(here.tokens).contains { Self.areOpposite(word, $0) } }) { return true }
        func numbers(_ tokens: [Token]) -> [String] { tokens.filter(\.isNumber).map(\.text) }
        let (number, found) = (numbers(quoted.tokens), numbers(here.tokens))
        if number.joined() != found.joined(), number.contains(where: { !found.contains($0) }), found.contains(where: { !number.contains($0) }) { return true }
        let (signs, shown) = (one.compactMap(\.sign), other.compactMap(\.sign))
        let (relations, printed) = (signs.filter(\.isRelation), shown.filter(\.isRelation))
        if relations.contains(where: { sign in !printed.contains { $0.states(sign) } }), printed.contains(where: { sign in !relations.contains { sign.states($0) } }) { return true }
        let (minus, minuses) = (signs.filter { $0 == .minus }.count, shown.filter { $0 == .minus }.count)
        if minuses > minus || minus > minuses && !shown.isEmpty { return true }
        // A symbol that stands here in the other case only is another one.
        if quoted.tokens.contains(where: { one in
            let alike = here.tokens.filter { $0.text == one.text }
            return !alike.isEmpty && !alike.contains { $0.isSame(as: one) }
        }) { return true }
        // Another plain letter in the same place is another quantity. A Greek one may have come out as a plain one.
        if quoted.tokens.count == here.tokens.count, !relations.isEmpty {
            return zip(quoted.tokens, here.tokens).contains { a, b in
                a.isMaths && b.isMaths && !a.isNumber && !b.isNumber && a.text != b.text && a.text.allSatisfy(\.isASCII) && b.text.allSatisfy(\.isASCII)
            }
        }
        return false
    }

    /// The tokens that are the same in both, in order, so that long words count most.
    private static func aligned(_ quoted: [Token], _ here: [Token]) -> [(quoted: Int, here: Int)] {
        func worth(_ one: Token, _ other: Token) -> Int { !one.isSame(as: other) ? 0 : one.isNumber || one.text.count < 3 ? 2 : 5 }
        // What is best from each pair of places on. Of equal ways, the one whose words stand closest together: a gap costs a little.
        var best = Array(repeating: Array(repeating: 0, count: here.count + 1), count: quoted.count + 1)
        for i in quoted.indices.reversed() {
            for j in here.indices.reversed() {
                let value = worth(quoted[i], here[j])
                best[i][j] = max(best[i + 1][j], best[i][j + 1], value > 0 ? value + best[i + 1][j + 1] : 0)
            }
        }
        var (i, j, pairs) = (0, 0, [(quoted: Int, here: Int)]())
        while i < quoted.count, j < here.count {
            let value = worth(quoted[i], here[j])
            if value > 0, best[i][j] == value + best[i + 1][j + 1] {
                pairs.append((i, j)); i += 1; j += 1
            } else if best[i][j] == best[i][j + 1] { j += 1 } else { i += 1 }
        }
        // The first words found may stand far before the rest, as a common word does. They are taken as late as they go.
        var next = here.count
        for at in pairs.indices.reversed() {
            if let later = (pairs[at].here..<next).last(where: { here[$0].isSame(as: quoted[pairs[at].quoted]) }), at + 1 < pairs.count { pairs[at].here = later }
            next = pairs[at].here
        }
        return pairs
    }
}
