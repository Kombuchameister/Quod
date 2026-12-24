import Foundation

/// User-selected preference for which math engine runs checks and plots.
public enum MathBackendPreference: String, Sendable, CaseIterable, Identifiable, Codable {
    case automatic
    case wolfram
    case sympy

    public var id: String { rawValue }

    public static let preferenceKey = "math.backend"

    public static var current: MathBackendPreference {
        get {
            guard let raw = UserDefaults.standard.string(forKey: preferenceKey),
                  let parsed = MathBackendPreference(rawValue: raw) else {
                return .automatic
            }
            return parsed
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: preferenceKey)
        }
    }

    public var title: String {
        switch self {
        case .automatic: "Automatic (Wolfram, else SymPy)"
        case .wolfram: "Wolfram"
        case .sympy: "SymPy (Python)"
        }
    }

    public var shortTitle: String {
        switch self {
        case .automatic: "Automatic"
        case .wolfram: "Wolfram"
        case .sympy: "SymPy"
        }
    }
}

extension MathBackendPreference {
    static let noEngine = "No math engine is set up, so nothing was sent to the model. Set up SymPy in Settings → Math Engine, or install Wolfram."

    /// The engine that a check would use now, or nil when none can run.
    public static func readyEngine(_ preference: MathBackendPreference = .current) async -> ActiveMathBackend? {
        guard Subprocess.sandboxProblem() == nil else { return nil }
        if preference != .sympy, await WolframRunner.unusable() == nil { return .wolfram }
        if preference != .wolfram, await SymPyRunner.resolvePython() != nil { return .sympy }
        return nil
    }

    /// Throws unless the chosen engine can run here.
    static func requireEngine(_ preference: MathBackendPreference, forPlot: Bool) async throws {
        if let problem = Subprocess.sandboxProblem() { throw QuodError(problem + " Nothing was sent to the model.") }
        try await requireEngine(preference, forPlot: forPlot, wolfram: { await WolframRunner.unusable() },
                                sympy: { await SymPyRunner.resolvePython(requirePlot: forPlot) != nil })
    }

    /// `wolfram` says why no kernel can be used, or nil when one can.
    static func requireEngine(_ preference: MathBackendPreference, forPlot: Bool, wolfram: () async -> String?, sympy: () async -> Bool) async throws {
        switch preference {
        case .wolfram:
            if let problem = await wolfram() { throw QuodError(problem + " Nothing was sent to the model.") }
        case .sympy:
            if await !sympy() {
                throw QuodError("\(forPlot ? "SymPy, NumPy and Matplotlib are" : "SymPy is") not set up yet, so nothing was sent to the model. Open Settings → Math Engine to set it up.")
            }
        case .automatic:
            guard let problem = await wolfram() else { return }
            if await !sympy() { throw QuodError(WolframRunner.kernels.isEmpty ? noEngine : problem + " SymPy is not set up either, so nothing was sent to the model.") }
        }
    }
}

/// The concrete math backend that actually executed a check or plot.
public enum ActiveMathBackend: String, Sendable, Codable {
    case wolfram
    case sympy

    public var displayName: String {
        switch self {
        case .wolfram: "Wolfram"
        case .sympy: "SymPy"
        }
    }

    public var scriptTitle: String {
        switch self {
        case .wolfram: "Wolfram Script"
        case .sympy: "SymPy Script"
        }
    }

    public var fileExtension: String {
        switch self {
        case .wolfram: "wl"
        case .sympy: "py"
        }
    }

    public var openActionTitle: String {
        switch self {
        case .wolfram: "Open in Mathematica"
        case .sympy: "Open .py Script"
        }
    }

    public var workingTitle: String {
        switch self {
        case .wolfram: "Wolfram's Working"
        case .sympy: "SymPy's Working"
        }
    }
}
