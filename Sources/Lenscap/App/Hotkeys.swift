import AppKit
import Carbon.HIToolbox

/// Everything the user can trigger from the menu bar or a global shortcut.
enum AppAction: String, CaseIterable, Identifiable {
    // General
    case allInOne, toggleDesktopIcons, openHistory, restoreQuickAccess, hideOverlays, openSettings
    // Screenshots
    case captureArea, capturePreviousArea, captureFullscreen, captureWindow, timerCapture, scrollingCapture, captureText
    case captureAreaCopy, captureAreaSave, captureAreaAnnotate, captureAreaPin, captureAreaUpload
    case captureFullscreenCopy, captureWindowCopy
    // Recording
    case recordVideo, recordGIF, recordStudio
    // Other
    case openAnnotate, annotateClipboard, pinClipboard, pinFile, closeAllPins

    var id: String { rawValue }

    enum Section: String, CaseIterable { case general = "General", screenshots = "Screenshots", recording = "Screen Recording", other = "Other" }

    var section: Section {
        switch self {
        case .allInOne, .toggleDesktopIcons, .openHistory, .restoreQuickAccess, .hideOverlays, .openSettings: return .general
        case .recordVideo, .recordGIF, .recordStudio: return .recording
        case .openAnnotate, .annotateClipboard, .pinClipboard, .pinFile, .closeAllPins: return .other
        default: return .screenshots
        }
    }

    var title: String {
        switch self {
        case .allInOne: return "All-In-One"
        case .toggleDesktopIcons: return "Toggle Desktop Icons"
        case .openHistory: return "Open Capture History"
        case .restoreQuickAccess: return "Restore Last Capture"
        case .hideOverlays: return "Temporarily Hide Overlays"
        case .openSettings: return "Open Settings"
        case .captureArea: return "Capture Area"
        case .capturePreviousArea: return "Capture Previous Area"
        case .captureFullscreen: return "Capture Fullscreen"
        case .captureWindow: return "Capture Window"
        case .timerCapture: return "Self-Timer"
        case .scrollingCapture: return "Scrolling Capture"
        case .captureText: return "Capture Text"
        case .captureAreaCopy: return "Capture Area & Copy to Clipboard"
        case .captureAreaSave: return "Capture Area & Save"
        case .captureAreaAnnotate: return "Capture Area & Annotate"
        case .captureAreaPin: return "Capture Area & Pin"
        case .captureAreaUpload: return "Capture Area & Upload"
        case .captureFullscreenCopy: return "Capture Fullscreen & Copy"
        case .captureWindowCopy: return "Capture Window & Copy"
        case .recordVideo: return "Record Screen"
        case .recordGIF: return "Record GIF"
        case .recordStudio: return "Record in Studio Mode"
        case .openAnnotate: return "Open Annotate…"
        case .annotateClipboard: return "Annotate from Clipboard"
        case .pinClipboard: return "Pin from Clipboard"
        case .pinFile: return "Pin Screenshot…"
        case .closeAllPins: return "Close All Pinned Screenshots"
        }
    }

    var symbol: String {
        switch self {
        case .allInOne: return "square.grid.2x2"
        case .toggleDesktopIcons: return "eye.slash"
        case .openHistory: return "clock.arrow.circlepath"
        case .restoreQuickAccess: return "arrow.uturn.backward.square"
        case .hideOverlays: return "rectangle.on.rectangle.slash"
        case .openSettings: return "gearshape"
        case .captureArea, .captureAreaCopy, .captureAreaSave, .captureAreaAnnotate, .captureAreaPin, .captureAreaUpload: return "viewfinder"
        case .capturePreviousArea: return "arrow.counterclockwise"
        case .captureFullscreen, .captureFullscreenCopy: return "display"
        case .captureWindow, .captureWindowCopy: return "macwindow"
        case .timerCapture: return "timer"
        case .scrollingCapture: return "arrow.down.to.line.compact"
        case .captureText: return "textformat"
        case .recordVideo: return "video"
        case .recordGIF: return "photo.on.rectangle.angled"
        case .recordStudio: return "film"
        case .openAnnotate: return "pencil.tip.crop.circle"
        case .annotateClipboard: return "doc.on.clipboard"
        case .pinClipboard, .pinFile: return "pin"
        case .closeAllPins: return "pin.slash"
        }
    }

    /// Default shortcut: Control-Shift + key. Chosen to avoid clashing with macOS's own ⌘⇧3/4/5.
    var defaultShortcut: Shortcut? {
        let cs = UInt32(controlKey | shiftKey)
        switch self {
        case .allInOne: return Shortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: cs)
        case .captureArea: return Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: cs)
        case .captureFullscreen: return Shortcut(keyCode: UInt32(kVK_ANSI_3), modifiers: cs)
        case .captureWindow: return Shortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: cs)
        case .capturePreviousArea: return Shortcut(keyCode: UInt32(kVK_ANSI_5), modifiers: cs)
        case .scrollingCapture: return Shortcut(keyCode: UInt32(kVK_ANSI_6), modifiers: cs)
        case .captureText: return Shortcut(keyCode: UInt32(kVK_ANSI_7), modifiers: cs)
        case .recordVideo: return Shortcut(keyCode: UInt32(kVK_ANSI_8), modifiers: cs)
        case .recordGIF: return Shortcut(keyCode: UInt32(kVK_ANSI_9), modifiers: cs)
        case .timerCapture: return Shortcut(keyCode: UInt32(kVK_ANSI_0), modifiers: cs)
        case .toggleDesktopIcons: return Shortcut(keyCode: UInt32(kVK_ANSI_D), modifiers: cs)
        case .openHistory: return Shortcut(keyCode: UInt32(kVK_ANSI_H), modifiers: cs)
        case .restoreQuickAccess: return Shortcut(keyCode: UInt32(kVK_ANSI_Z), modifiers: cs)
        default: return nil
        }
    }
}

struct Shortcut: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32 // Carbon modifier mask

    var stored: String { "\(keyCode):\(modifiers)" }
    init(keyCode: UInt32, modifiers: UInt32) { self.keyCode = keyCode; self.modifiers = modifiers }
    init?(stored: String) {
        let p = stored.split(separator: ":")
        guard p.count == 2, let k = UInt32(p[0]), let m = UInt32(p[1]) else { return nil }
        keyCode = k; modifiers = m
    }

    init(event: NSEvent) {
        keyCode = UInt32(event.keyCode)
        var m: UInt32 = 0
        let f = event.modifierFlags
        if f.contains(.command) { m |= UInt32(cmdKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.control) { m |= UInt32(controlKey) }
        modifiers = m
    }

    var cocoaModifiers: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { f.insert(.command) }
        if modifiers & UInt32(shiftKey) != 0 { f.insert(.shift) }
        if modifiers & UInt32(optionKey) != 0 { f.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { f.insert(.control) }
        return f
    }

    var keyString: String {
        switch Int(keyCode) {
        case kVK_Return: return "↩"
        case kVK_Space: return "Space"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        case kVK_Tab: return "⇥"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_F1: return "F1"; case kVK_F2: return "F2"; case kVK_F3: return "F3"; case kVK_F4: return "F4"
        case kVK_F5: return "F5"; case kVK_F6: return "F6"; case kVK_F7: return "F7"; case kVK_F8: return "F8"
        case kVK_F9: return "F9"; case kVK_F10: return "F10"; case kVK_F11: return "F11"; case kVK_F12: return "F12"
        default: break
        }
        // Translate via current keyboard layout.
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var len = 0
        data.withUnsafeBytes { raw in
            let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress!
            UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
        }
        return String(utf16CodeUnits: chars, count: len).uppercased()
    }

    /// Lowercase key equivalent for NSMenuItem.
    var menuKeyEquivalent: String {
        let s = keyString
        return s.count == 1 ? s.lowercased() : ""
    }

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + keyString
    }
}

/// Global hotkeys via Carbon (works without Accessibility permission).
@MainActor
final class HotkeyCenter {
    static let shared = HotkeyCenter()
    var handler: ((AppAction) -> Void)?
    private var refs: [EventHotKeyRef] = []
    private var idMap: [UInt32: AppAction] = [:]
    private var installed = false
    private(set) var failed: [AppAction] = []

    func shortcut(for a: AppAction) -> Shortcut? {
        if let s = UserDefaults.standard.string(forKey: PrefKey.hotkey(a.rawValue)) {
            return s.isEmpty ? nil : Shortcut(stored: s)
        }
        return a.defaultShortcut
    }

    func set(_ s: Shortcut?, for a: AppAction) {
        UserDefaults.standard.set(s?.stored ?? "", forKey: PrefKey.hotkey(a.rawValue))
        registerAll()
        NotificationCenter.default.post(name: .lenscapShortcutsChanged, object: nil)
    }

    func resetDefaults() {
        for a in AppAction.allCases { UserDefaults.standard.removeObject(forKey: PrefKey.hotkey(a.rawValue)) }
        registerAll()
        NotificationCenter.default.post(name: .lenscapShortcutsChanged, object: nil)
    }

    /// Temporarily drop all hotkeys (while recording a new shortcut).
    func suspend() { for r in refs { UnregisterEventHotKey(r) }; refs.removeAll() }

    func registerAll() {
        installIfNeeded()
        suspend()
        idMap.removeAll()
        failed.removeAll()
        var n: UInt32 = 1
        for a in AppAction.allCases {
            guard let s = shortcut(for: a) else { continue }
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: OSType(0x4C4E5343), id: n) // 'LNSC'
            let st = RegisterEventHotKey(s.keyCode, s.modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
            if st == noErr, let ref { refs.append(ref); idMap[n] = a } else { failed.append(a) }
            n += 1
        }
    }

    fileprivate func fire(_ id: UInt32) {
        guard let a = idMap[id] else { return }
        handler?(a)
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { MainActor.assumeIsolated { HotkeyCenter.shared.fire(id) } }
            return noErr
        }, 1, &spec, nil, nil)
    }

    // MARK: macOS built-in screenshot shortcuts

    /// Symbolic hotkey IDs for macOS screenshot shortcuts (⌘⇧3, ⌃⌘⇧3, ⌘⇧4, ⌃⌘⇧4, ⌘⇧5).
    private static let systemIDs = [28, 29, 30, 31, 184]

    /// Turn macOS's own screenshot shortcuts off and take over ⌘⇧3 / ⌘⇧4 / ⌘⇧5 (or restore them).
    func replaceSystemShortcuts(_ replace: Bool) {
        let domain = "com.apple.symbolichotkeys"
        let d = UserDefaults(suiteName: domain)
        var all = (d?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:])
        for id in Self.systemIDs {
            var entry = all["\(id)"] as? [String: Any] ?? [:]
            entry["enabled"] = !replace
            if entry["value"] == nil {
                let defaults: [Int: [Int]] = [28: [51, 20, 1179648], 29: [51, 20, 1441792], 30: [52, 21, 1179648],
                                              31: [52, 21, 1441792], 184: [53, 23, 1179648]]
                entry["value"] = ["type": "standard", "parameters": defaults[id] ?? []]
            }
            all["\(id)"] = entry
        }
        // Write through `defaults` so cfprefsd picks it up for the other domain.
        if let data = try? PropertyListSerialization.data(fromPropertyList: all, format: .xml, options: 0),
           let xml = String(data: data, encoding: .utf8) {
            run("/usr/bin/defaults", ["write", domain, "AppleSymbolicHotKeys", xml])
        }
        run("/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings", ["-u"])
        let cs = UInt32(cmdKey | shiftKey)
        if replace {
            set(Shortcut(keyCode: UInt32(kVK_ANSI_3), modifiers: cs), for: .captureFullscreen)
            set(Shortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: cs), for: .captureArea)
            set(Shortcut(keyCode: UInt32(kVK_ANSI_5), modifiers: cs), for: .allInOne)
        } else {
            for a in [AppAction.captureFullscreen, .captureArea, .allInOne] { UserDefaults.standard.removeObject(forKey: PrefKey.hotkey(a.rawValue)) }
            registerAll()
            NotificationCenter.default.post(name: .lenscapShortcutsChanged, object: nil)
        }
        UserDefaults.standard.set(replace, forKey: "replacedSystemShortcuts")
    }

    private func run(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try? p.run()
        p.waitUntilExit()
    }
}

extension Notification.Name {
    static let lenscapShortcutsChanged = Notification.Name("lenscapShortcutsChanged")
}
