import AppKit
import Combine
import ApplicationServices
import QuodCore
import ServiceManagement
import SwiftUI

enum Permissions {
    static var screen: Bool { CGPreflightScreenCaptureAccess() }
    static var accessibility: Bool { AXIsProcessTrusted() }

    /// macOS shows its own alert only until it has been turned down once, and says nothing after that. So the list is opened as well.
    static func askForScreen() {
        if !CGRequestScreenCaptureAccess() { open("Privacy_ScreenCapture") }
    }
    static func askForAccessibility() {
        let asking = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(asking) { open("Privacy_Accessibility") }
    }
    private static func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(pane)")!)
    }
}

struct SettingsView: View {
    @State private var shortcuts = Dictionary(uniqueKeysWithValues: Shortcut.Command.allCases.map { ($0, Shortcut.current($0)) })
    @State private var recording: Shortcut.Command?
    @State private var recorder: Any?
    @State private var shortcutProblem = ""
    @State private var isTesting = false
    @AppStorage(WolframRunner.kernelKey) private var kernel = ""
    @State private var provider = ModelProvider.current
    @State private var modelName = ModelProvider.current.model
    @State private var effort = ModelProvider.current.effort
    @State private var models: [ModelChoice] = []
    @State private var isLoading = false
    @State private var listProblem = ""
    @State private var loading: Task<Void, Never>?
    @State private var kernelStates: [String: String] = [:]
    @State private var key = ""
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var screen = Permissions.screen
    @State private var accessibility = Permissions.accessibility
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("Permissions") {
                permission("Screen Recording", "To read the selection you drag. macOS asks you to reopen Quod after you allow it.", screen, Permissions.askForScreen)
                permission("Accessibility", "To find which paper a window shows and read its text in the background. Newer versions of macOS list this under System & App Protection Override; their Accessibility list doesn't take Quod.", accessibility, Permissions.askForAccessibility)
                if !screen || !accessibility { addByHand }
            }
            Section("Shortcuts") {
                ForEach(Shortcut.Command.allCases) { command in
                    let shortcut = shortcuts[command] ?? command.standard
                    LabeledContent {
                        if shortcut != command.standard { Button("Reset") { stopRecording(); use(command.standard, for: command) } }
                        Button(recording == command ? "Press the keys…" : shortcut.title) {
                            let again = recording == command
                            stopRecording()
                            if !again { record(command) }
                        }
                    } label: {
                        Text(command.title)
                        Text(recording == command ? "Esc keeps the old one." : "Click to change it.")
                    }
                }
                if !shortcutProblem.isEmpty { Text(shortcutProblem).foregroundStyle(.red) }
                Toggle("Open at login", isOn: $opensAtLogin).onChange(of: opensAtLogin) { _, on in
                    try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    opensAtLogin = SMAppService.mainApp.status == .enabled
                }
            }
            Section {
                Picker("Read with", selection: $provider) { ForEach(ModelProvider.allCases) { Text($0.title).tag($0) } }
                    .onChange(of: provider) { ModelProvider.current = provider; load() }
                if provider.needsKey {
                    SecureField("API key", text: $key, prompt: Text(provider.isReady ? "Saved in your keychain" : "Paste your key"))
                        .onSubmit { Keys.save(key, for: provider); key = ""; load() }
                    Text("Press Return to save it in your keychain.").font(.callout).foregroundStyle(.secondary)
                } else if !provider.isReady {
                    Text("This tool isn't installed on your Mac.").foregroundStyle(.red)
                }
                Picker("Model", selection: $modelName) { ForEach(shownModels) { Text($0.name).tag($0.id) } }
                    .onChange(of: modelName) { UserDefaults.standard.set(modelName, forKey: provider.modelKey); fitLevel() }
                Picker("Thinking", selection: $effort) { ForEach(shownLevels, id: \.self) { Text(ModelProvider.levelName($0)).tag($0) } }
                    .onChange(of: effort) { UserDefaults.standard.set(effort, forKey: provider.effortKey) }
                    .disabled(shownLevels == [""])
                if isLoading {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Getting the models from \(provider.title)…").font(.callout).foregroundStyle(.secondary) }
                } else if !listProblem.isEmpty {
                    LabeledContent { Button("Try Again") { load() } } label: { Text("The model list couldn't be loaded. \(listProblem)").font(.callout).foregroundStyle(.secondary) }
                }
            } header: { Text("Model") } footer: {
                Text("For each check or plot, the model gets the selection, the paper's text and pictures of the pages around it. Wolfram runs on this Mac.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Wolfram") {
                Picker("Kernel", selection: $kernel) {
                    Text("Automatic").tag("")
                    ForEach(Array(Set(WolframRunner.kernels + (kernel.isEmpty ? [] : [kernel]))).sorted(), id: \.self) { Text(kernelTitle($0)).tag($0) }
                }
                Text("The program on this Mac that does the maths. Automatic takes the first one that works.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onAppear { load(); testKernels() }
        // A kernel may have been activated or lapsed since the window was last looked at.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in testKernels() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stopRecording() }
        .onReceive(timer) { _ in (screen, accessibility) = (Permissions.screen, Permissions.accessibility) }
    }

    private func record(_ command: Shortcut.Command) {
        HotKey.shared.unregister()
        (recording, shortcutProblem) = (command, "")
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { pressed(event, for: command) }
            return nil
        }
    }

    private func pressed(_ event: NSEvent, for command: Shortcut.Command) {
        let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 53, held.isEmpty { return stopRecording() }
        guard let new = Shortcut.recorded(key: Int(event.keyCode), modifiers: held, character: event.characters(byApplyingModifiers: []) ?? "") else {
            shortcutProblem = "Hold ⌘, ⌃ or ⌥ with the key, or use a function key."
            return
        }
        stopRecording()
        use(new, for: command)
    }

    private func use(_ new: Shortcut, for command: Shortcut.Command) {
        if let other = Shortcut.Command.allCases.first(where: { $0 != command && shortcuts[$0]?.key == new.key && shortcuts[$0]?.modifiers == new.modifiers }) {
            shortcutProblem = "\(new.title) already does “\(other.title)”."
            return
        }
        guard HotKey.shared.register(new, for: command) else {
            HotKey.shared.register(shortcuts[command] ?? command.standard, for: command)
            shortcutProblem = "Another app uses \(new.title). Choose a different one."
            return
        }
        UserDefaults.standard.set(new.stored, forKey: command.defaultsKey)
        shortcuts[command] = new
        shortcutProblem = ""
    }

    private func stopRecording() {
        guard let monitor = recorder else { return }
        NSEvent.removeMonitor(monitor)
        (recorder, recording, shortcutProblem) = (nil, nil, "")
        for command in Shortcut.Command.allCases { HotKey.shared.register(shortcuts[command] ?? command.standard, for: command) }
    }

    private func testKernels() {
        guard !isTesting else { return }
        isTesting = true
        Task {
            for path in WolframRunner.kernels {
                let (version, _) = await WolframRunner.test(path)
                kernelStates[path] = version.map { $0.isEmpty ? "works" : "\($0), works" } ?? "doesn't start"
            }
            isTesting = false
        }
    }

    /// The chosen model is always listed, even before the list is there or when it no longer has it.
    private var shownModels: [ModelChoice] {
        models.contains { $0.id == modelName } ? models : [ModelChoice(id: modelName, name: modelName, levels: [])] + models
    }

    private var shownLevels: [String] {
        guard let model = models.first(where: { $0.id == modelName }) else { return [effort] }
        return model.levels.isEmpty ? [""] : model.levels
    }

    private func kernelTitle(_ path: String) -> String { WolframRunner.name(path) + (kernelStates[path].map { " (\($0))" } ?? "") }

    private func load() {
        loading?.cancel()
        (models, listProblem, isLoading) = ([], "", true)
        (modelName, effort) = (provider.model, provider.effort)
        loading = Task {
            do {
                let found = try await ModelCatalog.choices(for: provider)
                if Task.isCancelled { return }
                models = found
                fitLevel()
            } catch { if Task.isCancelled { return }; listProblem = error.localizedDescription }
            isLoading = false
        }
    }

    /// Keeps the thinking level when the model takes it, else goes to the usual one or the nearest it has.
    private func fitLevel() {
        guard let model = models.first(where: { $0.id == modelName }), !model.levels.contains(effort) else { return }
        effort = model.levels.contains(provider.defaultEffort) ? provider.defaultEffort : model.levels.first ?? ""
    }

    /// Once an alert has been turned down, macOS may leave Quod out of its list, and then it has to be put there.
    private var addByHand: some View {
        LabeledContent {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().frame(width: 32, height: 32)
                    .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
                    .accessibilityLabel("Quod")
                Text("If Quod isn't in the list that opens, drag this icon into it, or press + there and choose Quod.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func permission(_ title: String, _ why: String, _ allowed: Bool, _ ask: @escaping () -> Void) -> some View {
        LabeledContent {
            if allowed { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green) } else { Button("Allow…", action: ask) }
        } label: {
            Text(title)
            Text(why)
        }
    }
}
