import AppKit
import Combine
import QuodCore
import SwiftUI

/// Where a new user is on the way to the first check.
@MainActor
final class WelcomeModel: ObservableObject {
    enum Step: Int, CaseIterable, Identifiable {
        case permissions = 1, model, engine, sample
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .permissions: "Let Quod see your selection"
            case .model: "Choose what reads the page"
            case .engine: "Set up the math engine"
            case .sample: "Try a sample check"
            }
        }
    }

    static let finishedKey = "welcome.finished"
    static var isFinished: Bool {
        get { UserDefaults.standard.bool(forKey: finishedKey) }
        set { UserDefaults.standard.set(newValue, forKey: finishedKey) }
    }

    @Published var screen = Permissions.screen
    @Published var accessibility = Permissions.accessibility
    @Published var provider = ModelProvider.current
    /// Nil while it is being found out, and empty when the model can be used.
    @Published var modelProblem: String?
    @Published var keyProblem = ""
    @Published var engine: ActiveMathBackend?
    @Published var isLookingForEngine = false
    @Published var installing: String?
    @Published var engineProblem = ""
    @Published var sampleProblem = ""
    @Published var isSampleDone = false
    private var lookup: Task<Void, Never>?
    private var setup: Task<Void, Never>?

    nonisolated static func next(permissions: Bool, model: Bool, engine: Bool, sample: Bool) -> Step? {
        zip(Step.allCases, [permissions, model, engine, sample]).first { !$0.1 }?.0
    }

    /// The first step that is not done yet, or nil at the end.
    var current: Step? { Self.next(permissions: screen && accessibility, model: modelProblem == "", engine: engine != nil, sample: isSampleDone) }

    func isDone(_ step: Step) -> Bool {
        switch step {
        case .permissions: screen && accessibility
        case .model: modelProblem == ""
        case .engine: engine != nil
        case .sample: isSampleDone
        }
    }

    func lookAtPermissions() {
        let now = (Permissions.screen, Permissions.accessibility)
        if now != (screen, accessibility) { (screen, accessibility) = now }
    }

    func choose(_ new: ModelProvider) {
        ModelProvider.current = new
        (provider, keyProblem) = (new, "")
        lookAtModel()
    }

    func lookAtModel() {
        lookup?.cancel()
        modelProblem = nil
        lookup = Task {
            let problem = await provider.problem() ?? ""
            if !Task.isCancelled { modelProblem = problem }
        }
    }

    /// False when the keychain did not take it.
    func save(key: String) -> Bool {
        do { try Keys.save(key, for: provider) } catch { keyProblem = error.localizedDescription; return false }
        keyProblem = ""
        lookAtModel()
        return true
    }

    func lookForEngine() {
        guard !isLookingForEngine, installing == nil else { return }
        isLookingForEngine = true
        Task {
            engine = await MathBackendPreference.readyEngine()
            isLookingForEngine = false
        }
    }

    func setUpSymPy() {
        guard installing == nil else { return }
        (installing, engineProblem) = ("Preparing…", "")
        setup = Task {
            do {
                _ = try await SymPyRunner.installManagedEnvironment { stage in Task { @MainActor in if self.installing != nil { self.installing = stage } } }
                // Someone who chose Wolfram earlier but has none would otherwise be no further.
                if MathBackendPreference.current == .wolfram { MathBackendPreference.current = .automatic }
            } catch { if !Task.isCancelled { engineProblem = error.localizedDescription } }
            installing = nil
            lookForEngine()
        }
    }

    func stopSetup() { setup?.cancel() }

    func openSample() {
        sampleProblem = ""
        do { try SamplePage.open() } catch { sampleProblem = "The sample page could not be opened. \(error.localizedDescription)" }
    }

    /// Called when a check has a result. It counts from the last step on only.
    func checkFinished() { if current == .sample { isSampleDone = true } }
}

/// Leads from the permissions to the first check, one step at a time.
struct WelcomeView: View {
    @ObservedObject var model: WelcomeModel
    var onOpenSettings: () -> Void = {}
    var onClose: () -> Void = {}
    @State private var key = ""
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Welcome to Quod").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text("Quod checks the math in papers while you read. Four steps lead to your first check.").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { ForEach(WelcomeModel.Step.allCases) { row($0) } }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
            Divider()
            HStack {
                Button("Open Settings…", action: onOpenSettings)
                Spacer()
                if model.current == nil {
                    Button("Done", action: onClose).keyboardShortcut(.defaultAction)
                } else {
                    Button("Skip Setup", action: onClose).help("Everything here is also in Settings")
                }
            }
            .padding(16)
        }
        .frame(width: 520)
        .onAppear { model.lookAtPermissions(); model.lookAtModel(); model.lookForEngine() }
        .onReceive(timer) { _ in model.lookAtPermissions() }
    }

    private func row(_ step: WelcomeModel.Step) -> some View {
        let isDone = model.isDone(step), isCurrent = model.current == step
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "\(step.rawValue).circle").font(.title3)
                .foregroundStyle(isDone ? Theme.green : isCurrent ? Color.accentColor : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(step.title).font(.headline).foregroundStyle(isDone || isCurrent ? .primary : .secondary)
                    .accessibilityLabel("Step \(step.rawValue) of 4: \(step.title)").accessibilityValue(isDone ? "Done" : isCurrent ? "Current step" : "Not done yet")
                    .accessibilityAddTraits(.isHeader)
                if isCurrent { details(step) } else if isDone { Text(summary(step)).font(.callout).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func summary(_ step: WelcomeModel.Step) -> String {
        switch step {
        case .permissions: "Screen Recording and Accessibility are allowed."
        case .model: "\(name) is ready."
        case .engine: "\(model.engine?.displayName ?? "The engine") is ready."
        case .sample: "That was a complete check. Press \(Shortcut.current(.check).title) in any paper to check, or \(Shortcut.current(.plot).title) to plot."
        }
    }

    @ViewBuilder private func details(_ step: WelcomeModel.Step) -> some View {
        switch step {
        case .permissions:
            permission("Screen Recording", "Takes the picture of what you select. macOS asks you to reopen Quod after you allow it, and this guide then goes on.", model.screen, Permissions.askForScreen)
            permission("Accessibility", "Finds out which paper a window shows and reads its text.", model.accessibility, Permissions.askForAccessibility)
        case .model:
            words("The model reads the selection and looks up definitions in the paper. Each check uses your Codex plan or is billed to your API key.")
            Picker("Read with", selection: Binding(get: { model.provider }, set: { model.choose($0) })) {
                ForEach(ModelProvider.allCases) { Text($0.title).tag($0) }
            }
            .fixedSize()
            .accessibilityLabel("Read with")
            if model.provider.needsKey {
                HStack {
                    SecureField("API key", text: $key, prompt: Text("Paste your API key")).labelsHidden().textFieldStyle(.roundedBorder).onSubmit(save).accessibilityLabel("API key")
                    Button("Save", action: save).disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if !model.keyProblem.isEmpty { problem(model.keyProblem) }
            } else if let text = model.modelProblem, !text.isEmpty {
                problem(text)
                Button("Try Again") { model.lookAtModel() }
            }
            if model.modelProblem == nil { waiting("Looking for \(name)…") }
        case .engine:
            words("The engine does the math on this Mac. Quod uses Wolfram if it is installed and activated. SymPy is free, and Quod can install it for itself. It covers less than Wolfram.")
            if let stage = model.installing {
                HStack { waiting(stage); Button("Cancel") { model.stopSetup() }.controlSize(.small) }
            } else if model.isLookingForEngine {
                waiting("Looking for an engine…")
            } else {
                if !model.engineProblem.isEmpty { problem(model.engineProblem) }
                HStack {
                    Button("Set Up SymPy") { model.setUpSymPy() }.buttonStyle(.borderedProminent)
                    Button("Look for Wolfram Again") { model.lookForEngine() }
                }
            }
        case .sample:
            words("Open the sample page, press \(Shortcut.current(.check).title), and drag over equation (1). The result appears beside it. This makes at least one request to \(name).")
            Button("Open Sample Page") { model.openSample() }.buttonStyle(.borderedProminent)
            if !model.sampleProblem.isEmpty { problem(model.sampleProblem) }
        }
    }

    private var name: String { model.provider == .codex ? "Codex" : model.provider.title }
    private func save() { if model.save(key: key) { key = "" } }

    private func words(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func problem(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(Theme.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
    private func waiting(_ text: String) -> some View { HStack(spacing: 6) { ProgressView().controlSize(.small); words(text) } }

    private func permission(_ title: String, _ why: String, _ allowed: Bool, _ ask: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) { Text(title); words(why) }
            Spacer(minLength: 12)
            if allowed { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.green) } else { Button("Allow…", action: ask).accessibilityLabel("Allow \(title)") }
        }
    }
}
