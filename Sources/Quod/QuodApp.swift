import AppKit
import Combine
import QuodCore
import SwiftUI

@main
@MainActor
final class QuodApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let history = HistoryModel()
    private let glossary = GlossaryModel()
    private lazy var model = CheckModel(history: history, glossary: glossary)
    private let overlay = SelectionOverlay()
    private var item: NSStatusItem?
    private var settings: NSWindow?
    private var historyWindow: NSWindow?
    private var glossaryWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private let welcome = WelcomeModel()
    private var watching: Set<AnyCancellable> = []
    private var pinnedPanels: [ResultPanel] = []
    private lazy var panel = ResultPanel(title: "Quod", kind: .check, content: ResultView(model: model, onOpenSettings: { [weak self] in self?.showSettings() }),
                                         toolbar: CheckToolbar(model: model, onPin: { [weak self] in self?.pinCurrentCheck() }))
    private lazy var plot = PlotModel(finder: model.finder, history: history, glossary: glossary)
    private lazy var plotPanel = ResultPanel(title: "Quod Plot", kind: .plot, content: PlotView(model: plot, onOpenSettings: { [weak self] in self?.showSettings() }),
                                             toolbar: PlotToolbar(model: plot, onPin: { [weak self] in self?.pinCurrentPlot() }))

    static func main() {
        let app = NSApplication.shared
        let delegate = QuodApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    /// The app icon's mark, a Q whose tail is the square that ends a proof, in the menu bar's own colour.
    static let menuBarImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let ring = NSBezierPath(ovalIn: NSRect(x: 3, y: 4, width: 11, height: 11))
            ring.lineWidth = 2.4
            NSColor.black.set()
            ring.stroke()
            let square = NSRect(x: 12, y: 2, width: 4, height: 4)
            square.insetBy(dx: -1, dy: -1).fill(using: .clear)
            square.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Quod"
        return image
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.editMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.menuBarImage
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.item = item
        HotKey.shared.action = { [weak self] in self?.select(for: $0) }
        var registered = true
        for command in Shortcut.Command.allCases where !HotKey.shared.register(.current(command), for: command) { registered = false }
        watchForResults()
        let allowed = registered && Permissions.screen && Permissions.accessibility
        // The guide leads through what is missing the first time. Later, Settings opens for it.
        if WelcomeModel.isFinished, !allowed { return showSettings() }
        if history.entries.isEmpty, !WelcomeModel.isFinished { return showWelcome() }
        Task {
            // Without a model or a math engine no check can run.
            let ready = await ModelProvider.current.problem() == nil
            let canRun = await MathBackendPreference.readyEngine() != nil
            if allowed, ready, canRun { WelcomeModel.isFinished = true } else if WelcomeModel.isFinished { showSettings() } else { showWelcome() }
        }
    }

    /// Tells VoiceOver how a check or plot came out, and the guide that there was one.
    private func watchForResults() {
        // The phase is published before it is set, so what goes with it is read one turn later.
        model.$phase.receive(on: DispatchQueue.main).sink { [weak self] phase in
            guard let self else { return }
            switch phase {
            case .done:
                guard let report = model.report else { return }
                welcome.checkFinished()
                Speech.announce(Speech.summary(of: report), in: panel)
            case .failed(let reason): Speech.announce("Could Not Check. \(reason)", in: panel)
            case .idle, .working: break
            }
        }.store(in: &watching)
        plot.$phase.receive(on: DispatchQueue.main).sink { [weak self] phase in
            guard let self else { return }
            switch phase {
            case .done: if let report = plot.report { Speech.announce("The plot is ready. \(report.plan.kind.title)", in: plotPanel) }
            case .failed(let reason): Speech.announce("Could Not Plot. \(reason)", in: plotPanel)
            case .idle, .working: break
            }
        }.store(in: &watching)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { showSettings(); return false }

    func applicationWillTerminate(_ notification: Notification) {
        WolframRunner.shutdownWarmWorkers()
        SymPyRunner.shutdownWarmWorkers()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for (command, title, action) in [(Shortcut.Command.check, "Check Selection", #selector(selectToCheck)),
                                         (.plot, "Plot Selection", #selector(selectToPlot))] {
            let shortcut = Shortcut.current(command)
            add(title, action, to: menu, key: shortcut.character).keyEquivalentModifierMask = shortcut.modifiers
        }
        add("Check Clipboard", #selector(checkFromClipboard), to: menu)
        add("Plot Clipboard", #selector(plotFromClipboard), to: menu)
        if model.report != nil || model.isWorking { add("Show Last Result", #selector(showResult), to: menu) }
        if plot.report != nil || plot.isWorking { add("Show Last Plot", #selector(showPlot), to: menu) }
        let historyItem = NSMenuItem(title: "History", action: nil, keyEquivalent: "")
        historyItem.submenu = makeHistoryMenu()
        menu.addItem(historyItem)
        let memoryTitle = glossary.factCount == 0 ? "Paper Memory…" : "Paper Memory (\(glossary.factCount))…"
        add(memoryTitle, #selector(showGlossaryWindow), to: menu)
        menu.addItem(.separator())
        if !Permissions.screen { add("Allow Screen Recording…", #selector(showSettings), to: menu) }
        if !Permissions.accessibility { add("Allow Accessibility…", #selector(showSettings), to: menu) }
        let modelMenuItem = NSMenuItem(title: "Model: \(ModelProvider.current.label)", action: nil, keyEquivalent: "")
        modelMenuItem.submenu = makeModelMenu()
        menu.addItem(modelMenuItem)
        let backendMenuItem = NSMenuItem(title: "Math Engine: \(MathBackendPreference.current.shortTitle)", action: nil, keyEquivalent: "")
        backendMenuItem.submenu = makeBackendMenu()
        menu.addItem(backendMenuItem)
        add("Settings…", #selector(showSettings), to: menu, key: ",")
        add("Setup Guide…", #selector(showWelcome), to: menu)
        add("About Quod", #selector(showAbout), to: menu)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Quod", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func selectToCheck() { select(for: .check) }
    @objc private func selectToPlot() { select(for: .plot) }
    @objc private func checkFromClipboard() {
        guard let provider = SendingNotice.agreed() else { return }
        model.checkClipboard(with: provider)
        panel.showInFront()
    }
    @objc private func plotFromClipboard() {
        guard let provider = SendingNotice.agreed() else { return }
        plot.plotClipboard(with: provider)
        plotPanel.showInFront()
    }

    private func pinCurrentCheck() {
        guard let report = model.report else { return }
        let pinnedModel = model.makePinnedCopy()
        let title = report.paperTitle.map { "Quod — \($0)" } ?? "Quod — \(report.overall.title)"
        let pinned = ResultPanel(
            title: title,
            kind: .check,
            content: ResultView(model: pinnedModel, onOpenSettings: { [weak self] in self?.showSettings() }),
            toolbar: CheckToolbar(model: pinnedModel)
        )
        presentPinned(pinned, relativeTo: panel)
    }

    private func pinCurrentPlot() {
        guard let report = plot.report else { return }
        let pinnedModel = plot.makePinnedCopy()
        let title = report.paperTitle.map { "Quod Plot — \($0)" } ?? "Quod Plot — \(report.plan.kind.title)"
        let pinned = ResultPanel(
            title: title,
            kind: .plot,
            content: PlotView(model: pinnedModel, onOpenSettings: { [weak self] in self?.showSettings() }),
            toolbar: PlotToolbar(model: pinnedModel)
        )
        presentPinned(pinned, relativeTo: plotPanel)
    }

    private func presentPinned(_ pinned: ResultPanel, relativeTo source: ResultPanel) {
        var origin = source.frame.origin
        origin.x += 28
        origin.y -= 28
        if let screen = source.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX), visible.maxX - pinned.frame.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - pinned.frame.height)
        }
        pinned.setFrameOrigin(origin)
        pinnedPanels.append(pinned)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: pinned, queue: .main) { [weak self, weak pinned] _ in
            guard let pinned else { return }
            MainActor.assumeIsolated {
                self?.pinnedPanels.removeAll { $0 === pinned }
            }
        }
        pinned.orderFrontRegardless()
    }

    private func select(for command: Shortcut.Command) {
        if overlay.isShown { return overlay.cancel() }
        guard Permissions.screen else { return showSettings() }
        guard let provider = SendingNotice.agreed() else { return }
        Task {
            guard let picked = await overlay.select(initialMode: command) else { return }
            let takesKeys = overlay.usedKeys || Speech.isOn
            switch picked.mode {
            case .check:
                model.check(picked.rect, with: provider)
                panel.show(beside: picked.rect, takingKeys: takesKeys)
            case .plot:
                plot.plot(picked.rect, with: provider)
                plotPanel.show(beside: picked.rect, takingKeys: takesKeys)
            }
        }
    }

    private func makeModelMenu() -> NSMenu {
        let submenu = NSMenu(title: "Model")
        let current = ModelProvider.current
        for provider in ModelProvider.allCases {
            let title = provider.isReady ? provider.title : "\(provider.title) (not ready)"
            let item = NSMenuItem(title: title, action: #selector(selectProvider(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = provider.rawValue
            item.state = provider == current ? .on : .off
            item.isEnabled = provider.isReady || provider == current
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        let checkHeader = NSMenuItem(title: "Check Thinking", action: nil, keyEquivalent: "")
        checkHeader.isEnabled = false
        submenu.addItem(checkHeader)
        let listed = ModelCatalog.levels(of: current.model, from: current)
        let levels = listed.isEmpty ? [""] : listed
        for level in levels {
            let item = NSMenuItem(title: ModelProvider.levelName(level), action: #selector(selectCheckEffort(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = level
            item.state = current.effort == level ? .on : .off
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        let plotHeader = NSMenuItem(title: "Plot Thinking", action: nil, keyEquivalent: "")
        plotHeader.isEnabled = false
        submenu.addItem(plotHeader)
        for level in levels {
            let item = NSMenuItem(title: ModelProvider.levelName(level), action: #selector(selectPlotEffort(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = level
            item.state = current.plotEffort == level ? .on : .off
            submenu.addItem(item)
        }
        return submenu
    }

    @objc private func selectProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let provider = ModelProvider(rawValue: raw) else { return }
        ModelProvider.current = provider
    }

    @objc private func selectCheckEffort(_ sender: NSMenuItem) {
        guard let level = sender.representedObject as? String else { return }
        var provider = ModelProvider.current
        provider.effort = level
    }

    @objc private func selectPlotEffort(_ sender: NSMenuItem) {
        guard let level = sender.representedObject as? String else { return }
        var provider = ModelProvider.current
        provider.plotEffort = level
    }

    private func makeBackendMenu() -> NSMenu {
        let submenu = NSMenu(title: "Math Engine")
        let current = MathBackendPreference.current
        for pref in MathBackendPreference.allCases {
            let item = NSMenuItem(title: pref.title, action: #selector(selectBackend(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = pref.rawValue
            item.state = pref == current ? .on : .off
            submenu.addItem(item)
        }
        return submenu
    }

    @objc private func selectBackend(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let pref = MathBackendPreference(rawValue: raw) else { return }
        MathBackendPreference.current = pref
    }

    @objc private func showResult() { panel.showInFront() }
    @objc private func showPlot() { plotPanel.showInFront() }

    private static let relativeDate: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    private func makeHistoryMenu() -> NSMenu {
        let submenu = NSMenu(title: "History")
        let recent = Array(history.entries.prefix(15))
        if recent.isEmpty {
            let empty = NSMenuItem(title: "No Scans Yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
        } else {
            let now = Date()
            for entry in recent {
                let age = now.timeIntervalSince(entry.date) < 60 * 60 * 24 * 7
                    ? Self.relativeDate.localizedString(for: entry.date, relativeTo: now)
                    : entry.date.formatted(date: .abbreviated, time: .shortened)
                let menuItem = NSMenuItem(title: "\(entry.title) — \(entry.shortSource) · \(age)", action: #selector(openHistoryMenuItem(_:)), keyEquivalent: "")
                menuItem.target = self
                menuItem.representedObject = entry.id
                if !entry.summary.isEmpty { menuItem.toolTip = entry.summary }
                let symbol = switch entry.kind {
                case .check: entry.verdict?.symbol ?? "checkmark.rectangle"
                case .plot: entry.plotKind?.symbol ?? "chart.xyaxis.line"
                }
                if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: entry.title) {
                    menuItem.image = image
                }
                submenu.addItem(menuItem)
            }
        }
        submenu.addItem(.separator())
        add("Show All History…", #selector(showHistoryWindow), to: submenu)
        if history.canClear {
            add("Clear History…", #selector(confirmClearHistory), to: submenu)
        }
        return submenu
    }

    @objc private func openHistoryMenuItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let entry = history.entries.first(where: { $0.id == id }) else { return }
        openHistoryEntry(entry)
    }

    private func openHistoryEntry(_ entry: HistoryEntry) {
        guard let loaded = history.load(entry) else { return }
        switch loaded.payload {
        case .check(let report):
            model.show(entryID: entry.id, report: report, thumbnail: loaded.thumbnail, selection: loaded.selection)
            panel.showInFront()
        case .plot(let report):
            plot.show(entryID: entry.id, report: report, thumbnail: loaded.thumbnail, selection: loaded.selection)
            plotPanel.showInFront()
        }
    }

    @objc private func showHistoryWindow() {
        if historyWindow == nil {
            let root = HistoryView(history: history) { [weak self] entry in
                self?.openHistoryEntry(entry)
            }
            let host = NSHostingController(rootView: root)
            let window = NSWindow(contentViewController: host)
            window.title = "Quod History"
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(CGSize(width: 580, height: 540))
            window.center()
            historyWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        historyWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func confirmClearHistory() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Clear all scan and plot history?"
        alert.informativeText = "This removes all saved checks, plots, and thumbnails from this Mac."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Clear History")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn, let problem = history.clear() {
            let failure = NSAlert()
            (failure.messageText, failure.informativeText, failure.alertStyle) = ("The history was not fully cleared", problem, .warning)
            failure.runModal()
        }
    }

    @objc private func showGlossaryWindow() {
        if glossaryWindow == nil {
            let host = NSHostingController(rootView: GlossaryView(glossary: glossary))
            let window = NSWindow(contentViewController: host)
            window.title = "Quod Paper Memory"
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(CGSize(width: 580, height: 500))
            window.center()
            glossaryWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        glossaryWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func showWelcome() {
        if welcomeWindow == nil {
            let view = WelcomeView(model: welcome, onOpenSettings: { [weak self] in self?.showSettings() }, onClose: { [weak self] in
                WelcomeModel.isFinished = true
                self?.welcomeWindow?.close()
            })
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Quod Setup"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.setContentSize(CGSize(width: 520, height: 560))
            window.center()
            welcomeWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        welcomeWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: Self.credits])
    }

    static var credits: NSAttributedString {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        centred.paragraphSpacing = 4
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor, .paragraphStyle: centred]
        let text = NSMutableAttributedString(string: "Checks the math in papers with Wolfram or SymPy.\n", attributes: plain)
        let home = "https://github.com/Kombuchameister/Quod"
        for (index, (title, address)) in [("Source code", home), ("Report a problem", home + "/issues"), ("MIT License", home + "/blob/main/LICENSE")].enumerated() {
            if index > 0 { text.append(NSAttributedString(string: "  ·  ", attributes: plain)) }
            text.append(NSAttributedString(string: title, attributes: plain.merging([.link: URL(string: address)!]) { $1 }))
        }
        return text
    }

    @objc private func showSettings() {
        if settings == nil {
            let settingsView = SettingsView(glossary: glossary) { [weak self] in self?.showGlossaryWindow() }
            let host = NSHostingController(rootView: settingsView)
            host.sizingOptions = []
            let window = NSWindow(contentViewController: host)
            window.title = "Quod Settings"
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            // Tall enough to show everything at once, unless the screen is too small for that.
            let all = NSHostingView(rootView: settingsView.fixedSize(horizontal: false, vertical: true)).fittingSize.height
            let room = (NSScreen.main?.visibleFrame.height ?? 800) - 40
            window.setContentSize(CGSize(width: 480, height: min(all, room)))
            window.center()
            settings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    /// An app without a menu bar of its own still needs these for ⌘C, ⌘V and the like to work in its windows.
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        let main = NSMenu(), holder = NSMenuItem()
        holder.submenu = edit
        main.addItem(NSMenuItem())
        main.addItem(holder)
        return main
    }
}

/// Floats over the paper without taking the keyboard from it until one of its fields is clicked.
@MainActor
final class ResultPanel: NSPanel, NSWindowDelegate {
    enum Kind: String {
        case check, plot
        var defaultSize: CGSize { self == .check ? CGSize(width: 500, height: 760) : CGSize(width: 540, height: 760) }
        var minimumSize: CGSize { CGSize(width: self == .check ? 400 : 440, height: 360) }
        fileprivate var sizeKey: String { "windowSize.\(rawValue)" }

        /// The size last dragged to, or the default, kept within the screen.
        func size(on screen: CGSize?, in defaults: UserDefaults = .standard) -> CGSize {
            var size = defaults.string(forKey: sizeKey).map { NSSizeFromString($0) } ?? defaultSize
            size.width = max(size.width, minimumSize.width)
            size.height = max(size.height, minimumSize.height)
            if let screen {
                size.width = min(size.width, screen.width - 40)
                size.height = min(size.height, screen.height - 40)
            }
            return size
        }

        func remember(_ size: CGSize, in defaults: UserDefaults = .standard) {
            defaults.set(NSStringFromSize(size), forKey: sizeKey)
        }
    }

    init<Content: View, Toolbar: View>(title: String, kind: Kind, content: Content, toolbar: Toolbar) {
        let size = kind.size(on: NSScreen.main?.visibleFrame.size)
        self.kind = kind
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: true)
        self.title = title
        titlebarAppearsTransparent = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: content)
        // The window's size is the user's to set, whatever the content would like.
        host.sizingOptions = []
        contentView = host
        let buttons = NSTitlebarAccessoryViewController()
        buttons.layoutAttribute = .trailing
        buttons.view = NSHostingView(rootView: toolbar)
        buttons.view.frame.size = CGSize(width: 100, height: 28)
        addTitlebarAccessoryViewController(buttons)
        setContentSize(size)
        edgeCursors.watch(host)
        delegate = self
    }

    private let kind: Kind
    private let edgeCursors = EdgeCursors()

    // A minimum set on the window is put back to nothing by the hosting view, so drags are held to it here.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        CGSize(width: max(frameSize.width, kind.minimumSize.width), height: max(frameSize.height, kind.minimumSize.height))
    }

    func windowDidEndLiveResize(_ notification: Notification) { kind.remember(frame.size) }

    private var hasBeenPlaced = false

    override func cancelOperation(_ sender: Any?) { close() }

    func showInFront() {
        if !hasBeenPlaced {
            center()
            hasBeenPlaced = true
        }
        // It was asked for from the menu, so it may take the keyboard, which the other ways of showing it do not.
        makeKeyAndOrderFront(nil)
    }

    /// Shows next to the selection, which counts from the main display's top left, and doesn't cover it where there is room.
    func show(beside rect: CGRect, takingKeys: Bool = false) {
        let spot = SelectionOverlay.fromTopLeft(rect)
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: spot.midX, y: spot.midY)) } ?? NSScreen.screens[0]
        setFrameOrigin(Self.origin(size: frame.size, beside: spot, in: screen.visibleFrame))
        hasBeenPlaced = true
        orderFrontRegardless()
        if takingKeys { makeKey() }
    }

    nonisolated static func origin(size: CGSize, beside spot: CGRect, in area: CGRect) -> CGPoint {
        let gap: CGFloat = 14
        let x = min(max(spot.midX - size.width / 2, area.minX), area.maxX - size.width)
        let y = min(max(spot.maxY - size.height, area.minY), area.maxY - size.height)
        let places = [CGPoint(x: spot.maxX + gap, y: y), CGPoint(x: spot.minX - gap - size.width, y: y),
                      CGPoint(x: x, y: spot.minY - gap - size.height), CGPoint(x: x, y: spot.maxY + gap)]
        return places.first { area.contains(CGRect(origin: $0, size: size)) } ?? CGPoint(x: area.maxX - size.width - gap, y: area.maxY - size.height - gap)
    }
}
