import AppKit

// MARK: - Cross-module contracts (v2). Keep additive.

@MainActor
extension Hub {
    /// Upload a file with the configured provider; copies the link, shows feedback. Implemented in Extras/Uploader.
    static var upload: (_ url: URL, _ completion: ((URL?) -> Void)?) -> Void = { _, c in
        HUD.show("Set up uploads in Settings → Uploads", symbol: "icloud.slash"); c?(nil)
    }
    static var uploadConfigured: () -> Bool = { false }
    /// Apply a named Annotate background preset to an image (scale = px/pt). Implemented in Annotate.
    static var applyBackgroundPreset: (_ image: CGImage, _ scale: CGFloat, _ presetName: String) -> CGImage? = { _, _, _ in nil }
    /// Names of saved Annotate background presets (for Settings pickers).
    static var backgroundPresetNames: () -> [String] = { [] }
    static var openHistory: () -> Void = {}
    static var restoreLastCapture: () -> Void = {}
    static var openSettings: (_ pane: String?) -> Void = { _ in }
    /// Current "hide desktop icons" wallpaper image for a screen honoring Settings → Wallpaper.
    static var wallpaperImage: (_ screen: NSScreen) -> CGImage? = { ImageUtil.wallpaper(for: $0) }
}

/// Cursor/click timeline recorded next to every screen recording (`<name>.cursor.json`), consumed by the Video Editor
/// for follow-cursor zooms, auto zooms on clicks, and (for Studio Mode recordings, where the real cursor is hidden)
/// re-rendering a smooth, resizable cursor.
struct CursorTrack: Codable {
    struct Event: Codable {
        enum Kind: String, Codable { case move, down, up, rightDown, rightUp, key }
        var t: Double          // seconds from the first video frame
        var x: Double          // video pixel coords, top-left origin
        var y: Double
        var kind: Kind
        var label: String? = nil   // keystroke text for .key
    }
    var version = 1
    var videoWidth: Double     // pixels
    var videoHeight: Double
    var pixelsPerPoint: Double
    var cursorHidden: Bool     // true = Studio Mode (cursor not baked into the video)
    var events: [Event] = []

    static func url(for video: URL) -> URL {
        video.deletingPathExtension().appendingPathExtension("cursor.json")
    }
    func save(for video: URL) {
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: CursorTrack.url(for: video)) }
    }
    static func load(for video: URL) -> CursorTrack? {
        guard let d = try? Data(contentsOf: url(for: video)) else { return nil }
        return try? JSONDecoder().decode(CursorTrack.self, from: d)
    }
    /// Move/copy the sidecar along with its video.
    static func move(from old: URL, to new: URL, copy: Bool = false) {
        let a = url(for: old), b = url(for: new)
        guard FileManager.default.fileExists(atPath: a.path) else { return }
        try? FileManager.default.removeItem(at: b)
        if copy { try? FileManager.default.copyItem(at: a, to: b) } else { try? FileManager.default.moveItem(at: a, to: b) }
    }
}

// MARK: - Shared visual language (dark HUD panels like the capture bar / recording controls)

enum Theme {
    static let hudCorner: CGFloat = 14
    static let accent = NSColor.controlAccentColor
    static let hudText = NSColor.white
    static let hudSecondary = NSColor.white.withAlphaComponent(0.6)
    static let hudHover = NSColor.white.withAlphaComponent(0.12)
    static let hudSelected = NSColor.white.withAlphaComponent(0.2)
    static let hudBorder = NSColor.white.withAlphaComponent(0.12)

    /// Dark frosted rounded background view used by all floating HUD panels.
    static func hudBackground(frame: NSRect, corner: CGFloat = hudCorner) -> NSVisualEffectView {
        let v = NSVisualEffectView(frame: frame)
        v.material = .hudWindow
        v.state = .active
        v.blendingMode = .behindWindow
        v.appearance = NSAppearance(named: .darkAqua)
        v.wantsLayer = true
        v.layer?.cornerRadius = corner
        v.layer?.cornerCurve = .continuous
        v.layer?.masksToBounds = true
        v.layer?.borderWidth = 1
        v.layer?.borderColor = hudBorder.cgColor
        return v
    }

    /// Borderless, non-activating floating panel that can still take key input.
    static func hudPanel(size: NSSize, level: NSWindow.Level = .floating) -> HUDPanel {
        let p = HUDPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = level
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.appearance = NSAppearance(named: .darkAqua)
        return p
    }
}

final class HUDPanel: NSPanel {
    var allowsKey = true
    override var canBecomeKey: Bool { allowsKey }
}

/// Icon-over-label button used in HUD bars (e.g. Area / Fullscreen / Window …).
final class HUDTileButton: NSButton {
    var isOn = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    private let symbol: String
    private let label: String

    init(symbol: String, label: String, target: AnyObject?, action: Selector?) {
        self.symbol = symbol
        self.label = label
        super.init(frame: NSRect(x: 0, y: 0, width: 70, height: 54))
        self.target = target
        self.action = action
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        toolTip = label
    }
    override var isFlipped: Bool { false }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: max(62, (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width + 18), height: 54) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        if isOn || hovering {
            (isOn ? Theme.hudSelected : Theme.hudHover).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 9, yRadius: 9).fill()
        }
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .regular)) {
            let tinted = NSImage(size: img.size, flipped: false) { r in
                img.draw(in: r); NSColor.white.set(); r.fill(using: .sourceAtop); return true
            }
            let s = tinted.size
            tinted.draw(in: NSRect(x: (bounds.width - s.width) / 2, y: bounds.height - 10 - s.height - 4, width: s.width, height: s.height))
        }
        let attr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: Theme.hudSecondary.withAlphaComponent(isOn ? 1 : 0.85)]
        let str = NSAttributedString(string: label, attributes: attr)
        str.draw(at: NSPoint(x: (bounds.width - str.size().width) / 2, y: 7))
    }
}
