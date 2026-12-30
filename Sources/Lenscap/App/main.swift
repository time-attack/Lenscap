import AppKit
import ServiceManagement

// `Lenscap --selftest` runs non-UI checks and exits.
if CommandLine.arguments.contains("--selftest") {
    let ok = MainActor.assumeIsolated { SelfTest.run() }
    exit(ok ? 0 : 1)
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()
        wireHub()
        if CommandLine.arguments.contains("--selftest-editor") {
            exit(EditorSelfTest.run() ? 0 : 1)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot-ui"), i + 1 < CommandLine.arguments.count {
            buildMainMenu(); UISnapshot.run(dir: URL(fileURLWithPath: CommandLine.arguments[i + 1])); return
        }
        buildMainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "LenscapStatusItem"
        setIdleIcon()
        statusItem.isVisible = Prefs.bool(PrefKey.showMenuBarIcon)
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let item = self.statusItem else { return }
                let want = Prefs.bool(PrefKey.showMenuBarIcon) || RecordingController.shared.isRecording
                if item.isVisible != want { item.isVisible = want }
            }
        }
        menu.delegate = self
        statusItem.menu = menu

        HotkeyCenter.shared.handler = { CaptureController.perform($0) }
        HotkeyCenter.shared.registerAll()
        NotificationCenter.default.addObserver(forName: .lenscapShortcutsChanged, object: nil, queue: .main) { _ in }

        RecordingController.shared.onStateChange = { [weak self] recording, elapsed in
            MainActor.assumeIsolated { self?.updateRecordingState(recording, elapsed) }
        }
        if Prefs.bool(PrefKey.hideDesktopIcons) { DesktopIcons.shared.setHidden(true) }

        if !ScreenCapturer.hasPermission {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { MainActor.assumeIsolated { Onboarding.show() } }
        } else if !UserDefaults.standard.bool(forKey: "didOnboard") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { MainActor.assumeIsolated { Onboarding.show() } }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls {
            if u.scheme?.lowercased() == "lenscap" { URLSchemeAPI.handle(u); continue }
            if u.pathExtension.lowercased() == "lenscap" { Hub.openProject(u) }
            else if ["mp4", "mov", "m4v"].contains(u.pathExtension.lowercased()) { Hub.editVideo(u) }
            else if let img = NSImage(contentsOf: u) { Hub.annotate(img, u) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { SettingsWindow.show() }
        return true
    }

    private func wireHub() {
        Hub.annotate = { img, url in Annotator.open(image: img, sourceURL: url) }
        Hub.openProject = { Annotator.openProject(url: $0) }
        Hub.pin = { PinManager.pin(image: $0) }
        Hub.editVideo = { VideoEditor.open(url: $0) }
        Hub.addHistory = { HistoryStore.shared.add($0) }
        Hub.showQuickAccess = { QuickAccess.shared.show($0) }
        Hub.recognizeText = { TextRecognizer.recognize($0) }
        Hub.setDesktopIconsHidden = { DesktopIcons.shared.setHidden($0) }
        Hub.desktopIconsHidden = { DesktopIcons.shared.hidden }
        Hub.upload = { url, done in Uploader.upload(url, progress: nil) { link in done?(link) } }
        Hub.uploadConfigured = { Uploader.isConfigured }
        Hub.openHistory = { HistoryWindow.show() }
        Hub.restoreLastCapture = { QuickAccess.shared.restoreLast() }
        Hub.openSettings = { SettingsWindow.show(pane: $0) }
        Hub.wallpaperImage = { Wallpapers.current(for: $0) }
        AnnoPublic.install()
    }

    /// Hidden main menu so standard shortcuts (copy, undo, close…) work inside editor windows.
    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Lenscap", action: #selector(about), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Lenscap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem(); main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Open…", action: #selector(openFile), keyEquivalent: "o").target = self
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let winItem = NSMenuItem(); main.addItem(winItem)
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        winItem.submenu = win
        NSApp.windowsMenu = win
        NSApp.mainMenu = main
    }

    // MARK: status item

    private func setIdleIcon() {
        let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Lenscap")
        img?.isTemplate = true
        statusItem.button?.image = img
        statusItem.button?.title = ""
        statusItem.button?.imagePosition = .imageOnly
        statusItem.menu = menu
        statusItem.button?.action = nil
    }

    private func updateRecordingState(_ recording: Bool, _ elapsed: TimeInterval) {
        statusItem.isVisible = recording || Prefs.bool(PrefKey.showMenuBarIcon)
        guard recording else { setIdleIcon(); return }
        let dot = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop recording")
        dot?.isTemplate = false
        statusItem.button?.image = dot?.withSymbolConfiguration(.init(paletteColors: [.white, .systemRed]))
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.title = Prefs.bool(PrefKey.recMenuBarTimer) ? String(format: " %d:%02d", Int(elapsed) / 60, Int(elapsed) % 60) : ""
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        // While recording, a click on the status item stops recording.
        statusItem.menu = nil
        statusItem.button?.target = self
        statusItem.button?.action = #selector(stopRecording)
    }

    @objc private func stopRecording() { RecordingController.shared.stop() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ a: AppAction, title: String? = nil, to m: NSMenu? = nil) {
            let item = NSMenuItem(title: title ?? a.title, action: #selector(runAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = a.rawValue
            if let s = HotkeyCenter.shared.shortcut(for: a), !s.menuKeyEquivalent.isEmpty {
                item.keyEquivalent = s.menuKeyEquivalent
                item.keyEquivalentModifierMask = s.cocoaModifiers
            }
            (m ?? menu).addItem(item)
        }
        func header(_ t: String) { menu.addItem(NSMenuItem.sectionHeader(title: t)) }
        if !ScreenCapturer.hasPermission {
            let p = NSMenuItem(title: "Grant Screen Recording Permission…", action: #selector(grantPermission), keyEquivalent: "")
            p.target = self
            p.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            menu.addItem(p)
            menu.addItem(.separator())
        }
        add(.allInOne)
        menu.addItem(.separator())
        header("Screenshots")
        [AppAction.captureArea, .capturePreviousArea, .captureFullscreen, .captureWindow, .timerCapture, .scrollingCapture, .captureText].forEach { add($0) }
        menu.addItem(.separator())
        header("Screen Recording")
        if RecordingController.shared.isRecording {
            let stop = NSMenuItem(title: "Stop Recording", action: #selector(stopRecording), keyEquivalent: "")
            stop.target = self
            menu.addItem(stop)
        } else {
            add(.recordVideo)
            add(.recordGIF)
            add(.recordStudio)
        }
        menu.addItem(.separator())
        header("Tools")
        add(.openAnnotate)
        add(.annotateClipboard)
        add(.pinFile)
        add(.pinClipboard)
        if PinManager.count > 0 {
            add(.closeAllPins)
            let unlock = NSMenuItem(title: "Unlock All Pinned Screenshots", action: #selector(unlockPins), keyEquivalent: "")
            unlock.target = self
            menu.addItem(unlock)
        }
        menu.addItem(.separator())
        add(.openHistory)
        if QuickAccess.shared.hasRecentlyClosed { add(.restoreQuickAccess) }
        add(.hideOverlays, title: QuickAccess.shared.hiddenTemporarily ? "Show Overlays" : "Temporarily Hide Overlays")
        add(.toggleDesktopIcons, title: DesktopIcons.shared.hidden ? "Show Desktop Icons" : "Hide Desktop Icons")
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let about = NSMenuItem(title: "About Lenscap", action: #selector(about), keyEquivalent: "")
        about.target = self
        menu.addItem(about)
        menu.addItem(withTitle: "Quit Lenscap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func runAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let a = AppAction(rawValue: raw) else { return }
        // Let the menu close before an overlay takes the screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { CaptureController.perform(a) } }
    }

    @objc private func unlockPins() { PinManager.unlockAll() }
    @objc func openSettings() { SettingsWindow.show() }
    @objc private func grantPermission() { Onboarding.show() }

    @objc private func about() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Lenscap",
            .credits: NSAttributedString(string: "A native screenshot & screen recording tool.\nBuilt for Sina."),
        ])
    }

    @objc private func openFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image, .movie, .mpeg4Movie, .init(filenameExtension: "lenscap") ?? .data]
        p.allowsMultipleSelection = true
        NSApp.activate()
        if p.runModal() == .OK { application(NSApp, open: p.urls) }
    }
}

// MARK: - First-run / permission window

@MainActor
enum Onboarding {
    private static var window: NSWindow?
    static func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 330), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Welcome to Lenscap"
        w.isReleasedWhenClosed = false
        let v = NSStackView()
        v.orientation = .vertical
        v.alignment = .leading
        v.spacing = 12
        v.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 24, right: 28)
        let title = NSTextField(labelWithString: "Lenscap lives in your menu bar")
        title.font = .systemFont(ofSize: 20, weight: .bold)
        let body = NSTextField(wrappingLabelWithString:
            "Click the viewfinder icon in the menu bar, or use the shortcuts:\n⌃⇧1 All-In-One   ⌃⇧2 Area   ⌃⇧3 Fullscreen   ⌃⇧4 Window\n⌃⇧6 Scrolling   ⌃⇧7 Text (OCR)   ⌃⇧8 Record   ⌃⇧9 GIF\n\nTo capture your screen, macOS needs you to allow Screen Recording for Lenscap. After enabling it, macOS may ask to quit & reopen the app.")
        body.font = .systemFont(ofSize: 13)
        body.preferredMaxLayoutWidth = 400
        let status = NSTextField(labelWithString: ScreenCapturer.hasPermission ? "✅ Screen Recording permission granted" : "⚠︎ Screen Recording permission not granted yet")
        status.font = .systemFont(ofSize: 13, weight: .semibold)
        let grant = NSButton(title: "Grant Permission", target: OnboardingTarget.shared, action: #selector(OnboardingTarget.grant))
        grant.bezelStyle = .rounded
        grant.keyEquivalent = "\r"
        let settings = NSButton(title: "Open Settings", target: OnboardingTarget.shared, action: #selector(OnboardingTarget.settings))
        settings.bezelStyle = .rounded
        let done = NSButton(title: "Done", target: OnboardingTarget.shared, action: #selector(OnboardingTarget.done))
        done.bezelStyle = .rounded
        let row = NSStackView(views: ScreenCapturer.hasPermission ? [settings, done] : [grant, settings, done])
        v.addArrangedSubview(title)
        v.addArrangedSubview(body)
        v.addArrangedSubview(status)
        v.addArrangedSubview(row)
        w.contentView = v
        w.center()
        window = w
        UserDefaults.standard.set(true, forKey: "didOnboard")
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }
    static func close() { window?.close(); window = nil }
}

final class OnboardingTarget: NSObject {
    static let shared = OnboardingTarget()
    @objc func grant() {
        MainActor.assumeIsolated {
            if !ScreenCapturer.requestPermission() { ScreenCapturer.openPermissionSettings() }
        }
    }
    @objc func settings() { MainActor.assumeIsolated { Onboarding.close(); SettingsWindow.show() } }
    @objc func done() { MainActor.assumeIsolated { Onboarding.close() } }
}
