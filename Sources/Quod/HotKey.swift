import AppKit
import Carbon.HIToolbox

/// The keyboard shortcut, any the user presses in Settings. It works in every app and needs no permission.
struct Shortcut: Equatable {
    /// What a shortcut starts. Each has its own, and its own place in the settings.
    enum Command: UInt32, CaseIterable, Identifiable {
        case check = 1, plot = 2
        var id: UInt32 { rawValue }
        var title: String { self == .check ? "Check a selection" : "Plot a selection" }
        var defaultsKey: String { self == .check ? "hotkey" : "hotkey.plot" }
        var standard: Shortcut { self == .check ? Shortcut.standard : Shortcut(key: kVK_ANSI_P, modifiers: [.control, .option], character: "p") }
    }

    /// The key's place on the keyboard, the modifiers held with it, and what the key types on this keyboard.
    var key: Int
    var modifiers: NSEvent.ModifierFlags
    var character: String

    static let standard = Shortcut(key: kVK_ANSI_Q, modifiers: [.control, .option], character: "q")
    static var current: Shortcut { current(.check) }
    static func current(_ command: Command) -> Shortcut { UserDefaults.standard.string(forKey: command.defaultsKey).flatMap(Shortcut.init(stored:)) ?? command.standard }

    private static let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                                       kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
    private static let names = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
                                kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                                kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟"]

    init(key: Int, modifiers: NSEvent.ModifierFlags, character: String) {
        (self.key, self.character) = (key, character)
        self.modifiers = modifiers.intersection([.command, .control, .option, .shift])
    }

    /// Nil for keys that would get in the way of typing: without ⌘, ⌃ or ⌥ only the function keys will do.
    static func recorded(key: Int, modifiers: NSEvent.ModifierFlags, character: String) -> Shortcut? {
        guard !modifiers.isDisjoint(with: [.command, .control, .option]) || functionKeys.contains(key) else { return nil }
        return Shortcut(key: key, modifiers: modifiers, character: character.lowercased())
    }

    init?(stored: String) {
        let parts = stored.split(separator: " ").compactMap { UInt($0) }
        guard parts.count == 3, let scalar = UInt32(exactly: parts[2]).flatMap(Unicode.Scalar.init) else { return nil }
        self.init(key: Int(parts[0]), modifiers: .init(rawValue: parts[1]), character: String(Character(scalar)))
    }

    var stored: String { "\(key) \(modifiers.rawValue) \(character.unicodeScalars.first?.value ?? 0)" }

    var title: String {
        let held: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let name = Self.names[key] ?? Self.functionKeys.firstIndex(of: key).map { "F\($0 + 1)" } ?? character.uppercased()
        return held.filter { modifiers.contains($0.0) }.map(\.1).joined() + name
    }

    var carbonModifiers: Int {
        let held: [(NSEvent.ModifierFlags, Int)] = [(.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)]
        return held.filter { modifiers.contains($0.0) }.reduce(0) { $0 | $1.1 }
    }
}

@MainActor
final class HotKey {
    static let shared = HotKey()
    var action: (Shortcut.Command) -> Void = { _ in }
    private var registered: [Shortcut.Command: EventHotKeyRef] = [:]
    private var installed = false

    /// False when another app already has the shortcut.
    @discardableResult
    func register(_ shortcut: Shortcut, for command: Shortcut.Command) -> Bool {
        if !installed {
            installed = true
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var pressed = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                if let command = Shortcut.Command(rawValue: pressed.id) { MainActor.assumeIsolated { HotKey.shared.action(command) } }
                return noErr
            }, 1, &kind, nil, nil)
        }
        unregister(command)
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(shortcut.key), UInt32(shortcut.carbonModifiers), EventHotKeyID(signature: 0x51554F44, id: command.rawValue),
                                         GetApplicationEventTarget(), 0, &reference)
        registered[command] = reference
        return status == noErr
    }

    /// While a new shortcut is being pressed, the old ones mustn't answer.
    func unregister(_ command: Shortcut.Command? = nil) {
        for each in command.map({ [$0] }) ?? Shortcut.Command.allCases {
            if let reference = registered.removeValue(forKey: each) { UnregisterEventHotKey(reference) }
        }
    }
}
