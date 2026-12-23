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
