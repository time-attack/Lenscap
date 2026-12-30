import AppKit

/// Floating, always-on-top screenshot pins.
@MainActor
enum PinManager {
    fileprivate static var pins: [PinFloatWindow] = []

    static var count: Int { pins.count }

    static func pin(image: NSImage) {
        let w = PinFloatWindow(image: image)
        pins.append(w)
        w.orderFrontRegardless()
        w.makeKey()
    }

    static func closeAll() {
        for w in pins { w.closePin(notify: false) }
        pins.removeAll()
    }

    /// Turn off Lock (click-through) mode on every pin.
    static func unlockAll() { for w in pins { w.setLocked(false) } }

    fileprivate static func remove(_ w: PinFloatWindow) { pins.removeAll { $0 === w } }
}

final class PinFloatWindow: NSPanel {
    let image: NSImage
    private let imageView: PinImageView
    private var zoom: CGFloat = 1
    private let baseSize: NSSize
    private(set) var locked = false
    private var unlockPanel: NSPanel?

    init(image: NSImage) {
        self.image = image
        var size = image.size
        if size.width < 1 || size.height < 1 { size = NSSize(width: 300, height: 200) }
        baseSize = size
        let screen = NSScreen.underMouse
        let maxW = screen.visibleFrame.width * 0.8, maxH = screen.visibleFrame.height * 0.8
        let fit = min(1, maxW / size.width, maxH / size.height)
        let initial = NSSize(width: size.width * fit, height: size.height * fit)
        let m = NSEvent.mouseLocation
        var origin = NSPoint(x: m.x - initial.width / 2, y: m.y - initial.height / 2)
        let vf = screen.visibleFrame
        origin.x = min(max(origin.x, vf.minX), vf.maxX - initial.width)
        origin.y = min(max(origin.y, vf.minY), vf.maxY - initial.height)
        imageView = PinImageView(frame: NSRect(origin: .zero, size: initial))
        super.init(contentRect: NSRect(origin: origin, size: initial), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        zoom = fit
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        imageView.image = image
        imageView.owner = self
        imageView.autoresizingMask = [.width, .height]
        contentView = imageView
        alphaValue = 1
    }

    override var canBecomeKey: Bool { true }

    // MARK: actions

    func closePin(notify: Bool = true) {
        if let u = unlockPanel { removeChildWindow(u); u.orderOut(nil) }
        unlockPanel = nil
        orderOut(nil)
        if notify { MainActor.assumeIsolated { PinManager.remove(self) } }
    }

    func setZoom(_ z: CGFloat) {
        let nz = min(max(z, 0.1), 6)
        let w = baseSize.width * nz, h = baseSize.height * nz
        guard w >= 40, h >= 24 else { return }
        zoom = nz
        let f = frame
        setFrame(NSRect(x: f.midX - w / 2, y: f.midY - h / 2, width: w, height: h), display: true)
        invalidateShadow()
        positionUnlock()
    }

    func setOpacity(_ a: CGFloat) { alphaValue = min(max(a, 0.1), 1) }

    func setLocked(_ on: Bool) {
        locked = on
        ignoresMouseEvents = on
        if on {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 26, height: 26), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.level = .floating; p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let b = NSButton(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Unlock pin")!, target: self, action: #selector(unlockTapped))
            b.bezelStyle = .circular
            b.isBordered = true
            b.toolTip = "Unlock pin"
            b.frame = p.contentView!.bounds
            p.contentView?.addSubview(b)
            unlockPanel = p
            addChildWindow(p, ordered: .above)
            positionUnlock()
            p.orderFrontRegardless()
        } else if let u = unlockPanel {
            removeChildWindow(u); u.orderOut(nil); unlockPanel = nil
        }
    }

    private func positionUnlock() {
        guard let u = unlockPanel else { return }
        u.setFrameOrigin(NSPoint(x: frame.maxX - 30, y: frame.maxY - 30))
    }

    @objc private func unlockTapped() { setLocked(false) }

    @objc func copyImage() { Output.copy(nsImage: image); HUD.show("Copied to clipboard", symbol: "doc.on.clipboard") }

    @objc func saveAs() {
        guard let cg = ImageUtil.cgImage(image) else { return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Lenscap-pin-\(UUID().uuidString).png")
        guard Output.write(cg, to: tmp) else { return }
        Output.saveAs(tmp, suggestedName: Output.fileName(kind: .area, ext: "png"))
        try? FileManager.default.removeItem(at: tmp)
    }

    @objc func annotate() { MainActor.assumeIsolated { Hub.annotate(image, nil) } }
    @objc func toggleLock() { setLocked(!locked) }
    @objc func closeTapped() { closePin() }
    @objc func closeAllTapped() { MainActor.assumeIsolated { PinManager.closeAll() } }
    @objc func actualSize() { setZoom(1) }
    @objc func opacityPicked(_ m: NSMenuItem) { setOpacity(CGFloat(m.tag) / 100) }

    func contextMenu() -> NSMenu {
        let m = NSMenu()
        func add(_ t: String, _ sel: Selector, _ key: String = "", symbol: String? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: sel, keyEquivalent: key)
            i.target = self
            if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            m.addItem(i)
            return i
        }
        _ = add("Copy", #selector(copyImage), "c", symbol: "doc.on.doc")
        _ = add("Save As…", #selector(saveAs), "s", symbol: "square.and.arrow.down")
        _ = add("Annotate", #selector(annotate), symbol: "pencil.tip.crop.circle")
        m.addItem(.separator())
        let lock = add("Lock (Click Through)", #selector(toggleLock), symbol: "lock")
        lock.state = locked ? .on : .off
        let op = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        op.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        let sub = NSMenu()
        for pct in [100, 75, 50, 25] {
            let i = NSMenuItem(title: "\(pct)%", action: #selector(opacityPicked(_:)), keyEquivalent: "")
            i.tag = pct; i.target = self
            i.state = abs(alphaValue * 100 - CGFloat(pct)) < 3 ? .on : .off
            sub.addItem(i)
        }
        op.submenu = sub
        m.addItem(op)
        _ = add("Actual Size", #selector(actualSize), "0", symbol: "arrow.up.left.and.arrow.down.right")
        m.addItem(.separator())
        _ = add("Close", #selector(closeTapped), "w", symbol: "xmark")
        if MainActor.assumeIsolated({ PinManager.count }) > 1 { _ = add("Close All Pins", #selector(closeAllTapped)) }
        return m
    }

    // MARK: input

    override func keyDown(with e: NSEvent) {
        let cmd = e.modifierFlags.contains(.command)
        let step: CGFloat = e.modifierFlags.contains(.shift) ? 10 : 1
        switch Int(e.keyCode) {
        case 53: closePin(); return
        case 123: setFrameOrigin(NSPoint(x: frame.minX - step, y: frame.minY)); return
        case 124: setFrameOrigin(NSPoint(x: frame.minX + step, y: frame.minY)); return
        case 125: setFrameOrigin(NSPoint(x: frame.minX, y: frame.minY - step)); return
        case 126: setFrameOrigin(NSPoint(x: frame.minX, y: frame.minY + step)); return
        default: break
        }
        if cmd, let c = e.charactersIgnoringModifiers {
            switch c {
            case "=", "+": setZoom(zoom * 1.15); return
            case "-", "_": setZoom(zoom / 1.15); return
            case "0": setZoom(1); return
            case "c": copyImage(); return
            case "w": closePin(); return
            case "s": saveAs(); return
            default: break
            }
        }
        super.keyDown(with: e)
    }

    fileprivate func handleScroll(_ e: NSEvent) {
        let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 8
        if e.modifierFlags.contains(.option) {
            setOpacity(alphaValue + dy * 0.004)
        } else {
            setZoom(zoom * (1 + dy * 0.004))
        }
    }

    fileprivate func handleMagnify(_ e: NSEvent) { setZoom(zoom * (1 + e.magnification)) }
}

final class PinImageView: NSView {
    weak var owner: PinFloatWindow?
    var image: NSImage? {
        didSet {
            layer?.contents = image.flatMap { ImageUtil.cgImage($0) }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.minificationFilter = .trilinear
        applyStyle()
        styleObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyStyle() }
        }
    }
    private var styleObserver: Any?
    deinit { if let o = styleObserver { NotificationCenter.default.removeObserver(o) } }

    /// Rounded corners / border / window shadow from Settings → Advanced → Pinned Screenshots (read live).
    func applyStyle() {
        let d = UserDefaults.standard
        let rounded = d.object(forKey: PrefKey.pinRoundedCorners) as? Bool ?? true
        let border = d.object(forKey: PrefKey.pinBorder) as? Bool ?? false
        let shadow = d.object(forKey: PrefKey.pinShadow) as? Bool ?? true
        layer?.cornerRadius = rounded ? 10 : 0
        layer?.borderWidth = border ? 1 : 0
        layer?.borderColor = NSColor.white.withAlphaComponent(0.55).cgColor
        if window?.hasShadow != shadow { window?.hasShadow = shadow; window?.invalidateShadow() }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); applyStyle() }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { owner?.closePin(); return }
        window?.makeKey()
        window?.performDrag(with: e)
    }
    override func rightMouseDown(with e: NSEvent) {
        guard let menu = owner?.contextMenu() else { return }
        NSMenu.popUpContextMenu(menu, with: e, for: self)
    }
    override func scrollWheel(with e: NSEvent) { owner?.handleScroll(e) }
    override func magnify(with e: NSEvent) { owner?.handleMagnify(e) }
    override func keyDown(with e: NSEvent) { owner?.keyDown(with: e) }
}
