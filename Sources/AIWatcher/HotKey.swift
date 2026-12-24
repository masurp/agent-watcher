import AppKit
import Carbon.HIToolbox

/// The menu bar panel, opened and closed the way a click on its icon does.
enum StatusPanel {
    static func toggle() {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let button = NSApp.windows.compactMap(\.contentView).flatMap(all).compactMap { $0 as? NSStatusBarButton }.first
        DebugHook.log(button == nil ? "no status bar button found" : "clicking status bar button")
        button?.performClick(nil)
    }
}

/// A system-wide keyboard shortcut for the panel. Registered hot keys need no permission:
/// macOS reports only this one combination, never other typing.
final class HotKey {
    static let shared = HotKey()
    static let setting = "shortcut"

    enum Choice: String, CaseIterable, Identifiable {
        case controlOption = "⌃⌥A", optionCommand = "⌥⌘A", all = "⌃⌥⌘A", off = "Off"
        var id: String { rawValue }
        var modifiers: Int? {
            switch self {
            case .controlOption: return controlKey | optionKey
            case .optionCommand: return optionKey | cmdKey
            case .all: return controlKey | optionKey | cmdKey
            case .off: return nil
            }
        }
    }

    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Registers the shortcut chosen in settings, in place of the previous one.
    func apply() {
        if let key { UnregisterEventHotKey(key) }
        key = nil
        let choice = UserDefaults.standard.string(forKey: Self.setting).flatMap(Choice.init) ?? .controlOption
        guard let modifiers = choice.modifiers else { return }
        if handler == nil {
            var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { StatusPanel.toggle() }
                return noErr
            }, 1, &pressed, nil, &handler)
        }
        let id = EventHotKeyID(signature: 0x4147_5754, id: 1)      // "AGWT"
        let result = RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &key)
        DebugHook.log("shortcut \(choice.rawValue): \(result == noErr ? "registered" : "failed (\(result))")")
    }
}
