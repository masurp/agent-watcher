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

/// System-wide keyboard shortcuts for the panel and the dashboard. Registered hot keys need no
/// permission: macOS reports only these combinations, never other typing.
final class HotKey {
    static let shared = HotKey()

    enum Target: UInt32, CaseIterable {
        case panel = 1, dashboard = 2

        var setting: String { self == .panel ? "shortcut" : "dashboardShortcut" }
        /// The first is the default. ⌥⌘D is left out: macOS uses it to hide the Dock.
        var choices: [String] { self == .panel ? ["⌃⌥A", "⌥⌘A", "⌃⌥⌘A", "Off"] : ["⌃⌥D", "⌃⌥⌘D", "Off"] }
        var keyCode: Int { self == .panel ? kVK_ANSI_A : kVK_ANSI_D }
    }

    /// Shows or hides the dashboard; set by the store.
    var onDashboard: () -> Void = {}
    private var keys: [Target: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x4147_5754      // "AGWT"

    static func modifiers(_ choice: String) -> Int {
        (choice.contains("⌃") ? controlKey : 0) | (choice.contains("⌥") ? optionKey : 0) | (choice.contains("⌘") ? cmdKey : 0)
    }

    /// Registers the shortcuts chosen in settings, in place of the previous ones.
    func apply() {
        keys.values.forEach { UnregisterEventHotKey($0) }
        keys = [:]
        installHandler()
        for target in Target.allCases {
            let stored = UserDefaults.standard.string(forKey: target.setting)
            let choice = stored.flatMap { target.choices.contains($0) ? $0 : nil } ?? target.choices[0]
            guard choice != "Off" else { continue }
            var key: EventHotKeyRef?
            let result = RegisterEventHotKey(UInt32(target.keyCode), UInt32(Self.modifiers(choice)),
                                             EventHotKeyID(signature: Self.signature, id: target.rawValue),
                                             GetApplicationEventTarget(), 0, &key)
            keys[target] = key
            DebugHook.log("shortcut \(choice): \(result == noErr ? "registered" : "failed (\(result))")")
        }
    }

    private func installHandler() {
        guard handler == nil else { return }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard let target = Target(rawValue: id.id) else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async {
                DebugHook.log("shortcut pressed: \(target)")
                target == .panel ? StatusPanel.toggle() : HotKey.shared.onDashboard()
            }
            return noErr
        }, 1, &pressed, nil, &handler)
    }

    /// Delivers the event macOS sends for a shortcut, for the debug hook.
    func simulate(_ target: Target) {
        var event: EventRef?
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
        var id = EventHotKeyID(signature: Self.signature, id: target.rawValue)
        SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                          MemoryLayout<EventHotKeyID>.size, &id)
        SendEventToEventTarget(event, GetApplicationEventTarget())
        ReleaseEvent(event)
    }
}
