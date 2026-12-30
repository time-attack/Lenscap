import AppKit

/// Hides desktop icons by covering them with a window that shows the wallpaper (no Finder restart needed).
/// The wallpaper honors Settings → Wallpaper (desktop / built-in / image / color).
@MainActor
final class DesktopIcons {
    static let shared = DesktopIcons()
    private var covers: [NSWindow] = []
    private(set) var hidden = false
    private var observers: [(NotificationCenter, Any)] = []
    private var generation = 0
    private var lastSignature = ""

    func setHidden(_ h: Bool) {
        guard h != hidden else { return }
        hidden = h
        if h { installObservers(); refresh() } else { generation += 1; uncover(); removeObservers() }
    }

    /// Re-render the covers (e.g. after the wallpaper setting changed or the Space changed).
    func refresh() {
        guard hidden else { return }
        generation += 1
        let gen = generation
        Task { await cover(generation: gen) }
    }

    private func installObservers() {
        guard observers.isEmpty else { return }
        lastSignature = DesktopIcons.wallpaperSignature
        let nc = NotificationCenter.default, ws = NSWorkspace.shared.notificationCenter
        observers.append((nc, nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DesktopIcons.shared.refresh() }
        }))
        observers.append((ws, ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if UserDefaults.standard.object(forKey: PrefKey.wallpaperUpdateOnSpaces) as? Bool ?? true { DesktopIcons.shared.refresh() }
            }
        }))
        observers.append((nc, nc.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DesktopIcons.shared.settingsMaybeChanged() }
        }))
    }

    private func settingsMaybeChanged() {
        let sig = DesktopIcons.wallpaperSignature
        if sig != lastSignature { lastSignature = sig; refresh() }
    }

    private static var wallpaperSignature: String {
        [PrefKey.wallpaperMode, PrefKey.wallpaperBuiltin, PrefKey.wallpaperImagePath, PrefKey.wallpaperColor]
            .map { "\(UserDefaults.standard.object(forKey: $0) ?? "")" }.joined(separator: "|")
    }

    private func removeObservers() {
        for (c, o) in observers { c.removeObserver(o) }
        observers.removeAll()
    }

    private func uncover() {
        for w in covers { w.orderOut(nil) }
        covers.removeAll()
    }

    private func cover(generation gen: Int) async {
        var fresh: [NSWindow] = []
        for screen in NSScreen.screens {
            let img = await Wallpapers.currentAsync(for: screen)
            guard hidden, gen == generation else { return }
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.setFrame(screen.frame, display: false)
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            w.isReleasedWhenClosed = false
            w.hasShadow = false
            w.animationBehavior = .none
            let v = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.wantsLayer = true
            if let img {
                v.layer?.contents = img
                v.layer?.contentsGravity = .resizeAspectFill
            } else {
                v.layer?.backgroundColor = NSColor.black.cgColor
            }
            w.contentView = v
            fresh.append(w)
        }
        guard hidden, gen == generation else { return }
        for w in fresh { w.orderFront(nil) }
        let old = covers
        covers = fresh
        for w in old { w.orderOut(nil) }
    }
}
