import AppKit
import QuodCore
import SwiftUI

@main
@MainActor
final class QuodApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let history = HistoryModel()
    private lazy var model = CheckModel(history: history)
    private let overlay = SelectionOverlay()
    private var item: NSStatusItem?
    private var settings: NSWindow?
    private var historyWindow: NSWindow?
    private lazy var panel = ResultPanel(title: "Quod", size: CGSize(width: 460, height: 620), content: ResultView(model: model))
    private lazy var plot = PlotModel(finder: model.finder, history: history)
    private lazy var plotPanel = ResultPanel(title: "Quod Plot", size: CGSize(width: 520, height: 700), content: PlotView(model: plot))

    static func main() {
        let app = NSApplication.shared
        let delegate = QuodApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.editMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "checkmark.rectangle", accessibilityDescription: "Quod")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.item = item
        HotKey.shared.action = { [weak self] in self?.select(for: $0) }
        var registered = true
        for command in Shortcut.Command.allCases where !HotKey.shared.register(.current(command), for: command) { registered = false }
        if !registered || !Permissions.screen || !Permissions.accessibility { showSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { showSettings(); return false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for (command, title, action) in [(Shortcut.Command.check, "Check Selection", #selector(selectToCheck)),
                                         (.plot, "Plot Selection", #selector(selectToPlot))] {
            let shortcut = Shortcut.current(command)
            add(title, action, to: menu, key: shortcut.character).keyEquivalentModifierMask = shortcut.modifiers
        }
        if model.report != nil || model.isWorking { add("Show Last Result", #selector(showResult), to: menu) }
        if plot.report != nil || plot.isWorking { add("Show Last Plot", #selector(showPlot), to: menu) }
        let historyItem = NSMenuItem(title: "History", action: nil, keyEquivalent: "")
        historyItem.submenu = makeHistoryMenu()
        menu.addItem(historyItem)
        menu.addItem(.separator())
        if !Permissions.screen { add("Allow Screen Recording…", #selector(showSettings), to: menu) }
        if !Permissions.accessibility { add("Allow Accessibility…", #selector(showSettings), to: menu) }
        menu.addItem(NSMenuItem(title: "Reads with \(ModelProvider.current.label)", action: nil, keyEquivalent: ""))
        add("Settings…", #selector(showSettings), to: menu, key: ",")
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

    private func select(for command: Shortcut.Command) {
        if overlay.isShown { return overlay.cancel() }
        guard Permissions.screen else { return showSettings() }
        Task {
            guard let rect = await overlay.select() else { return }
            switch command {
            case .check:
                model.check(rect)
                panel.show(beside: rect)
            case .plot:
                plot.plot(rect)
                plotPanel.show(beside: rect)
            }
        }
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
        if !history.entries.isEmpty {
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
        if alert.runModal() == .alertFirstButtonReturn {
            history.clear()
        }
    }

    @objc private func showSettings() {
        if settings == nil {
            let host = NSHostingController(rootView: SettingsView())
            host.sizingOptions = []
            let window = NSWindow(contentViewController: host)
            window.title = "Quod Settings"
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            // Tall enough to show everything at once, unless the screen is too small for that.
            let all = NSHostingView(rootView: SettingsView().fixedSize(horizontal: false, vertical: true)).fittingSize.height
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
final class ResultPanel: NSPanel {
    init<Content: View>(title: String, size: CGSize, content: Content) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .utilityWindow], backing: .buffered, defer: true)
        self.title = title
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = NSHostingView(rootView: content)
        setContentSize(size)
    }

    private var hasBeenPlaced = false

    override func cancelOperation(_ sender: Any?) { close() }

    func showInFront() {
        if !hasBeenPlaced {
            center()
            hasBeenPlaced = true
        }
        orderFrontRegardless()
    }

    /// Shows next to the selection, which counts from the main display's top left, and doesn't cover it where there is room.
    func show(beside rect: CGRect) {
        let spot = SelectionOverlay.fromTopLeft(rect)
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: spot.midX, y: spot.midY)) } ?? NSScreen.screens[0]
        setFrameOrigin(Self.origin(size: frame.size, beside: spot, in: screen.visibleFrame))
        hasBeenPlaced = true
        orderFrontRegardless()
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
