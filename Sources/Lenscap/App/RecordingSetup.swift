import AppKit
import AVFoundation

/// Selection + options panel shown before a recording starts.
///
///   ┌ ⚙  [1920] × [786]  ⤢  ⌗ ┐
///   └ 🎙  🔊  📷  ✦  ⌘        ┘
///   ┌ Record GIF       ⌥↩ ┐
///   └ Record Video      ↩ ┘
///   [ Record in Studio Mode ]
@MainActor
enum RecordingSetup {
    static func present(format: RecordingFormat, initialRect: CGRect? = nil) {
        if RecordingController.shared.isRecording { RecordingController.shared.stop(); return }
        var o = SelectionOptions(mode: .areaOrWindow)
        o.adjustable = true
        o.freeze = false
        if let r = initialRect { o.initialRect = r }
        else if Prefs.bool(PrefKey.recRememberSelection) {
            let s = Prefs.string(PrefKey.recLastRect)
            if !s.isEmpty { o.initialRect = NSRectFromString(s) }
        }
        let primary = format == .gif ? "gif" : (format == .studio ? "studio" : "video")
        o.actions = [SelectionAction(primary, "Record", "record.circle")]
        o.altReturnAction = primary == "gif" ? "video" : "gif"
        o.hint = "Select an area to record · Space for window · Return for fullscreen"
        o.accessory = { RecordingPanel(overlay: $0, primary: primary) }
        SelectionOverlay.begin(o) { r in
            guard let r else { return }
            if r.action == "settings" { Hub.openSettings("recording"); return }
            let f: RecordingFormat
            switch r.action ?? primary {
            case "gif": f = .gif
            case "studio": f = .studio
            default: f = .video
            }
            if r.windowID == nil { Prefs.set(NSStringFromRect(r.rect), PrefKey.recLastRect) }
            RecordingController.shared.start(format: f, selection: r)
        }
    }

    // MARK: devices

    static func microphones() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }
    static func cameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices
    }
}

@MainActor
final class RecordingPanel: NSObject, SelectionAccessory {
    let view: NSView
    private weak var overlay: SelectionOverlay?
    private let sizeGroup: HUDSizeGroup
    private var toggles: [String: HUDIconButton] = [:]
    private let primary: String

    private static let toggleDefs: [(key: String, symbol: String, tip: String)] = [
        (PrefKey.recMic, "mic", "Microphone · right-click to choose a device"),
        (PrefKey.recSystemAudio, "speaker.wave.2", "Computer audio"),
        (PrefKey.recCamera, "video", "Camera · right-click to choose a device"),
        (PrefKey.recShowClicks, "cursorarrow.click.2", "Highlight clicks"),
        (PrefKey.recShowKeystrokes, "command", "Show keystrokes"),
    ]

    init(overlay: SelectionOverlay, primary: String) {
        self.overlay = overlay
        self.primary = primary
        sizeGroup = HUDSizeGroup(overlay: overlay, showFit: true)
        let container = NSView()
        view = container
        super.init()
        let width: CGFloat = 340

        // Group 1: settings + size, then toggles.
        let settings = HUDIconButton(symbol: "slider.horizontal.3", tip: "Recording settings", side: 36, target: self, action: #selector(settingsTapped))
        let row1 = NSStackView(views: [settings, sizeGroup])
        row1.spacing = 8
        row1.alignment = .centerY
        var toggleViews: [NSView] = []
        for d in Self.toggleDefs {
            let b = HUDIconButton(symbol: d.symbol, tip: d.tip, side: 44, target: self, action: #selector(toggleTapped(_:)))
            b.isToggle = true
            b.isOn = Prefs.bool(d.key)
            b.identifier = NSUserInterfaceItemIdentifier(d.key)
            if d.key == PrefKey.recMic { b.menu = deviceMenu(mic: true) }
            if d.key == PrefKey.recCamera { b.menu = deviceMenu(mic: false) }
            toggles[d.key] = b
            toggleViews.append(b)
        }
        let row2 = NSStackView(views: toggleViews)
        row2.distribution = .equalSpacing
        row2.spacing = 10
        let sep = NSBox(); sep.boxType = .separator
        let g1Stack = NSStackView(views: [row1, sep, row2])
        g1Stack.orientation = .vertical
        g1Stack.alignment = .leading
        g1Stack.spacing = 8
        g1Stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        sep.widthAnchor.constraint(equalToConstant: width - 24).isActive = true
        row2.widthAnchor.constraint(equalToConstant: width - 24).isActive = true
        let g1Size = NSSize(width: width, height: g1Stack.fittingSize.height)

        // Group 2: Record GIF / Record Video.
        let gifPrimary = primary == "gif"
        let gif = HUDRowButton(symbol: "photo.on.rectangle.angled", label: "Record GIF", hint: gifPrimary ? "↩" : "⌥↩", target: self, action: #selector(recordTapped(_:)))
        gif.identifier = NSUserInterfaceItemIdentifier("gif")
        let video = HUDRowButton(symbol: "video.fill", label: "Record Video", hint: gifPrimary ? "⌥↩" : "↩", target: self, action: #selector(recordTapped(_:)))
        video.identifier = NSUserInterfaceItemIdentifier("video")
        let studio = HUDRowButton(symbol: "film.stack", label: "Record in Studio Mode", hint: primary == "studio" ? "↩" : "", target: self, action: #selector(recordTapped(_:)))
        studio.identifier = NSUserInterfaceItemIdentifier("studio")
        studio.toolTip = "Hides the real cursor and records cursor movement separately, so the Video Editor can add smooth zooms and a re-rendered cursor."

        let rowH: CGFloat = 50
        let g3H: CGFloat = 54
        let g2H: CGFloat = rowH * 2 + 6
        let gap: CGFloat = 10
        let total = g1Size.height + gap + g2H + gap + g3H
        container.frame = NSRect(x: 0, y: 0, width: width, height: total)

        let g1 = Theme.hudBackground(frame: NSRect(x: 0, y: total - g1Size.height, width: width, height: g1Size.height))
        g1Stack.frame = g1.bounds
        g1.addSubview(g1Stack)
        let g2 = Theme.hudBackground(frame: NSRect(x: 0, y: g3H + gap, width: width, height: g2H))
        gif.frame = NSRect(x: 0, y: rowH + 3, width: width, height: rowH)
        video.frame = NSRect(x: 0, y: 3, width: width, height: rowH)
        let mid = NSBox(frame: NSRect(x: 16, y: rowH + 3, width: width - 32, height: 1)); mid.boxType = .separator
        g2.addSubview(gif); g2.addSubview(video); g2.addSubview(mid)
        let g3 = Theme.hudBackground(frame: NSRect(x: 0, y: 0, width: width, height: g3H))
        studio.frame = g3.bounds.insetBy(dx: 0, dy: 3)
        g3.addSubview(studio)
        for g in [g1, g2, g3] { container.addSubview(g) }
        container.appearance = NSAppearance(named: .darkAqua)
        container.shadow = hudGroupShadow()
    }

    func selectionChanged(_ o: SelectionOverlay) {
        sizeGroup.update(from: o)
        for d in Self.toggleDefs { toggles[d.key]?.isOn = Prefs.bool(d.key) }
    }

    private func deviceMenu(mic: Bool) -> NSMenu {
        let m = NSMenu()
        let key = mic ? PrefKey.recMicDevice : PrefKey.recCameraDevice
        let current = Prefs.string(key)
        let def = NSMenuItem(title: mic ? "System Default Microphone" : "Default Camera", action: #selector(devicePicked(_:)), keyEquivalent: "")
        def.target = self
        def.representedObject = [key, ""]
        def.state = current.isEmpty ? .on : .off
        m.addItem(def)
        m.addItem(.separator())
        for d in mic ? RecordingSetup.microphones() : RecordingSetup.cameras() {
            let it = NSMenuItem(title: d.localizedName, action: #selector(devicePicked(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = [key, d.uniqueID]
            it.state = d.uniqueID == current ? .on : .off
            m.addItem(it)
        }
        return m
    }

    @objc private func devicePicked(_ item: NSMenuItem) {
        guard let pair = item.representedObject as? [String], pair.count == 2 else { return }
        Prefs.set(pair[1], pair[0])
        let enableKey = pair[0] == PrefKey.recMicDevice ? PrefKey.recMic : PrefKey.recCamera
        Prefs.set(true, enableKey)
        toggles[enableKey]?.isOn = true
        toggles[enableKey]?.menu = deviceMenu(mic: enableKey == PrefKey.recMic)
        overlay?.refocus()
    }

    @objc private func toggleTapped(_ b: HUDIconButton) {
        guard let key = b.identifier?.rawValue else { return }
        if NSEvent.modifierFlags.contains(.option), let m = b.menu {
            m.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
            return
        }
        let on = !Prefs.bool(key)
        Prefs.set(on, key)
        b.isOn = on
        if key == PrefKey.recShowKeystrokes, on, !AXIsProcessTrusted() {
            HUD.show("Keystrokes need Accessibility access", symbol: "hand.raised", duration: 2.5)
        }
        overlay?.refocus()
    }

    @objc private func settingsTapped() { overlay?.confirm(action: "settings") }
    @objc private func recordTapped(_ b: HUDRowButton) { overlay?.confirm(action: b.identifier?.rawValue ?? primary) }
}
