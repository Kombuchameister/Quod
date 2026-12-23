import Foundation

/// Parses and formats simple Wolfram numeric expressions for plot sliders and range zoom controls.
enum PlotMathValue {
    /// Parses decimals, scientific notation (`1e-3`, `10^-3`, `2.5*10^-4`, `2.5*^-4`), fractions (`-3/4`), and `Pi` multiples (`Pi/2`, `-2 Pi`).
    /// Returns `nil` for symbolic expressions containing variables or functions.
    static func parse(_ raw: String) -> Double? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\[Pi]", with: "Pi")
        guard !trimmed.isEmpty else { return nil }

        // Plain decimal or e-notation
        if let direct = Double(trimmed), direct.isFinite {
            return direct
        }

        // Wolfram mantissa*^exponent notation, e.g. 2.5*^-4
        if let range = trimmed.range(of: #"^([+-]?(?:\d+\.?\d*|\.\d+))\*\^\s*([+-]?\d+)$"#, options: .regularExpression),
           range.lowerBound == trimmed.startIndex, range.upperBound == trimmed.endIndex {
            let parts = trimmed.components(separatedBy: "*^")
            if parts.count == 2,
               let mantissa = Double(parts[0].trimmingCharacters(in: .whitespaces)),
               let exp = Double(parts[1].trimmingCharacters(in: .whitespaces)) {
                let value = mantissa * pow(10.0, exp)
                return value.isFinite ? value : nil
            }
        }

        // Scientific notation: [coeff *] 10^exp (with optional parens around exp)
        if let regex = try? NSRegularExpression(pattern: #"^(?:([+-]?(?:\d+\.?\d*|\.\d+))\s*\*\s*)?([+-]?)10\^\(?([+-]?\d+)\)?$"#),
           let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) {
            let ns = trimmed as NSString
            let coeff: Double
            if match.range(at: 1).location != NSNotFound {
                guard let parsed = Double(ns.substring(with: match.range(at: 1))) else { return nil }
                coeff = parsed
            } else {
                coeff = 1.0
            }
            let sign = match.range(at: 2).location != NSNotFound && ns.substring(with: match.range(at: 2)) == "-" ? -1.0 : 1.0
            guard let exp = Double(ns.substring(with: match.range(at: 3))) else { return nil }
            let value = sign * coeff * pow(10.0, exp)
            return value.isFinite ? value : nil
        }

        // Optional denominator: `<numerator> / <denom>`
        let slashParts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if slashParts.count == 2 {
            guard let num = parseTerm(String(slashParts[0])),
                  let den = parseTerm(String(slashParts[1])),
                  den != 0 else { return nil }
            let value = num / den
            return value.isFinite ? value : nil
        }

        return parseTerm(trimmed)
    }

    private static func parseTerm(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let d = Double(s), d.isFinite { return d }

        let lowered = s.lowercased()
        if lowered == "pi" || lowered == "+pi" { return .pi }
        if lowered == "-pi" { return -.pi }

        // Coefficient multiplying Pi: e.g. "2 Pi", "-3*Pi", "0.5Pi"
        if let regex = try? NSRegularExpression(pattern: #"^([+-]?(?:\d+\.?\d*|\.\d+))\s*\*?\s*[Pp]i$"#),
           let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) {
            let coeffStr = (s as NSString).substring(with: match.range(at: 1))
            guard let coeff = Double(coeffStr) else { return nil }
            let value = coeff * .pi
            return value.isFinite ? value : nil
        }
        return nil
    }

    /// Formats a numeric value cleanly for Wolfram Language (converting `e` notation to `*10^`).
    static func format(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == 0 { return "0" }
        let formatted = String(format: "%.4g", value)
        if let eIndex = formatted.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            let mantissa = String(formatted[..<eIndex])
            var expStr = String(formatted[formatted.index(after: eIndex)...])
            if expStr.hasPrefix("+") { expStr.removeFirst() }
            if let expInt = Int(expStr) {
                return "\(mantissa)*10^\(expInt)"
            }
        }
        return formatted
    }

    /// Scales `[from, to]` around its midpoint by `factor` (e.g. `0.5` zoom in, `2.0` zoom out).
    /// When `positiveOnly` is true (e.g. Log X), keeps `from > 0`.
    static func zoomRange(from: String, to: String, factor: Double, positiveOnly: Bool) -> (from: String, to: String)? {
        guard factor > 0, factor.isFinite,
              let lo = parse(from), let hi = parse(to),
              lo.isFinite, hi.isFinite, hi > lo else {
            return nil
        }
        let newLo: Double
        let newHi: Double
        if positiveOnly, lo > 0 {
            let logMid = 0.5 * (log10(lo) + log10(hi))
            let halfSpan = 0.5 * (log10(hi) - log10(lo)) * factor
            newLo = max(pow(10.0, logMid - halfSpan), 1e-12)
            newHi = max(pow(10.0, logMid + halfSpan), newLo * 1.1)
        } else {
            let mid = 0.5 * (lo + hi)
            let halfSpan = 0.5 * (hi - lo) * factor
            var candidateLo = mid - halfSpan
            let candidateHi = mid + halfSpan
            if positiveOnly, candidateLo <= 0 {
                candidateLo = max(candidateHi / 1000.0, 1e-9)
            }
            guard candidateHi > candidateLo else { return nil }
            newLo = candidateLo
            newHi = candidateHi
        }
        return (format(newLo), format(newHi))
    }
}
