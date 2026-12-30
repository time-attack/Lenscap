import AppKit
import AVFoundation
import QuartzCore

// MARK: - Panel factory

@MainActor
enum RecPanels {
    static func make(frame: NSRect, clickThrough: Bool = true) -> NSPanel {
        let p = HUDPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.allowsKey = false
        p.setFrame(frame, display: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .screenSaver
        p.ignoresMouseEvents = clickThrough
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = NSView(frame: NSRect(origin: .zero, size: frame.size))
        v.wantsLayer = true
        v.autoresizingMask = [.width, .height]
        p.contentView = v
        return p
    }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let d = base.fontDescriptor.withDesign(.rounded), let f = NSFont(descriptor: d, size: size) { return f }
        return base
    }
}

// MARK: - Click ripple (captured)

/// A click marker: a solid inner ring that pops out plus a thin outer ring that keeps expanding and fades.
@MainActor
enum RecRipple {
    struct Style {
        var color: NSColor = NSColor(hex: Prefs.string(PrefKey.recClickColor))
        var size: CGFloat = CGFloat(max(14, Prefs.double(PrefKey.recClickSize)))
        var filled: Bool = Prefs.bool(PrefKey.recClickFilled)
        var animated: Bool = Prefs.bool(PrefKey.recClickAnimation)
    }

    /// Container layer (frame centred on `point`) holding the inner + outer ring.
    static func make(at point: CGPoint, style s: Style) -> CALayer {
        let box = s.size * 2.2
        let root = CALayer()
        root.frame = CGRect(x: point.x - box / 2, y: point.y - box / 2, width: box, height: box)
        let c = CGPoint(x: box / 2, y: box / 2)
        func ring(diameter: CGFloat, width: CGFloat, alpha: CGFloat, fill: Bool) -> CAShapeLayer {
            let l = CAShapeLayer()
            l.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            l.position = c
            l.path = CGPath(ellipseIn: l.bounds.insetBy(dx: width / 2, dy: width / 2), transform: nil)
            l.lineWidth = width
            l.strokeColor = s.color.withAlphaComponent(alpha).cgColor
            l.fillColor = fill ? s.color.withAlphaComponent(0.28).cgColor : NSColor.clear.cgColor
            l.shadowColor = s.color.cgColor
            l.shadowOpacity = 0.35
            l.shadowRadius = 3
            l.shadowOffset = .zero
            return l
        }
        let inner = ring(diameter: s.size, width: max(2.5, s.size / 11), alpha: 0.95, fill: s.filled)
        inner.name = "inner"
        let outer = ring(diameter: s.size * 1.7, width: max(1, s.size / 26), alpha: 0.55, fill: false)
        outer.name = "outer"
        root.addSublayer(outer)
        root.addSublayer(inner)
        return root
    }

    /// Static state at progress 0...1 (used for previews and the non-animated style).
    static func apply(_ root: CALayer, progress p: CGFloat) {
        let inner = root.sublayers?.first { $0.name == "inner" }
        let outer = root.sublayers?.first { $0.name == "outer" }
        let ease = 1 - pow(1 - p, 3)
        inner?.transform = CATransform3DMakeScale(0.45 + 0.55 * ease, 0.45 + 0.55 * ease, 1)
        inner?.opacity = Float(p < 0.55 ? 1 : max(0, 1 - (p - 0.55) / 0.45))
        outer?.transform = CATransform3DMakeScale(0.55 + 0.75 * ease, 0.55 + 0.75 * ease, 1)
        outer?.opacity = Float(p < 0.15 ? p / 0.15 : max(0, 1 - (p - 0.15) / 0.85))
    }

    static func animate(_ root: CALayer, duration: Double = 0.6, completion: @escaping () -> Void) {
        let inner = root.sublayers?.first { $0.name == "inner" }
        let outer = root.sublayers?.first { $0.name == "outer" }
        apply(root, progress: 1)    // final model state (invisible)
        func group(_ fromScale: CGFloat, _ toScale: CGFloat, opacity: [Float], times: [NSNumber]) -> CAAnimationGroup {
            let s = CABasicAnimation(keyPath: "transform.scale")
            s.fromValue = fromScale; s.toValue = toScale
            s.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            let o = CAKeyframeAnimation(keyPath: "opacity")
            o.values = opacity; o.keyTimes = times
            let g = CAAnimationGroup()
            g.animations = [s, o]
            g.duration = duration
            return g
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        inner?.add(group(0.45, 1, opacity: [1, 1, 0], times: [0, 0.55, 1]), forKey: "ripple")
        outer?.add(group(0.55, 1.3, opacity: [0, 0.9, 0], times: [0, 0.15, 1]), forKey: "ripple")
        CATransaction.commit()
    }
}

@MainActor
final class RecClickOverlay {
    let window: NSPanel
    private var monitors: [Any] = []
    private let style = RecRipple.Style()
    private var held: CALayer?

    init(screen: NSScreen) {
        window = RecPanels.make(frame: screen.frame)
    }

    func start() {
        window.orderFrontRegardless()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
            return e
        }) { monitors.append(l) }
    }

    private func handle(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: down(at: NSEvent.mouseLocation)
        default: up()
        }
    }

    private func down(at global: CGPoint) {
        guard let root = window.contentView, let layer = root.layer else { return }
        let p = CGPoint(x: global.x - window.frame.minX, y: global.y - window.frame.minY)
        guard root.bounds.contains(p) else { return }
        let r = RecRipple.make(at: p, style: style)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.addSublayer(r)
        if style.animated {
            CATransaction.commit()
            RecRipple.animate(r) { r.removeFromSuperlayer() }
        } else {
            // Static marker held while the button is down.
            RecRipple.apply(r, progress: 0.5)
            r.sublayers?.forEach { $0.opacity = 1 }
            CATransaction.commit()
            held?.removeFromSuperlayer()
            held = r
        }
    }

    private func up() {
        guard let h = held else { return }
        held = nil
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        CATransaction.setCompletionBlock { h.removeFromSuperlayer() }
        h.opacity = 0
        CATransaction.commit()
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        window.orderOut(nil)
    }
}

// MARK: - Keystroke HUD (captured)

/// Rounded glyph card like "⇧⌘F", warm dark translucent or light.
@MainActor
final class RecKeystrokeCard: NSView {
    let dark: Bool
    let fontSize: CGFloat
    private let blur = NSVisualEffectView()
    private let tint = CALayer()
    private let label = NSTextField(labelWithString: "")

    init(dark: Bool, fontSize: CGFloat) {
        self.dark = dark
        self.fontSize = fontSize
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        blur.autoresizingMask = [.width, .height]
        addSubview(blur)
        // Warm dark tint (reads brown over warm content, charcoal over cool content) or near-white.
        tint.backgroundColor = dark ? NSColor(srgbRed: 0.16, green: 0.12, blue: 0.11, alpha: 0.72).cgColor
                                    : NSColor(white: 1, alpha: 0.86).cgColor
        layer?.addSublayer(tint)
        layer?.borderWidth = 1
        layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.08)).cgColor
        label.textColor = dark ? NSColor.white.withAlphaComponent(0.95) : NSColor(white: 0.12, alpha: 1)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingHead
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Set text and resize to fit. Returns the new size.
    @discardableResult
    func set(_ text: String, maxWidth: CGFloat) -> NSSize {
        let attr: [NSAttributedString.Key: Any] = [.font: RecPanels.font(fontSize, .semibold), .kern: fontSize * 0.06,
                                                   .foregroundColor: label.textColor ?? NSColor.white]
        label.attributedStringValue = NSAttributedString(string: text, attributes: attr)
        let ts = label.attributedStringValue.size()
        let padX = fontSize * 0.62, padY = fontSize * 0.42
        let w = min(maxWidth, ceil(ts.width) + padX * 2), h = ceil(ts.height) + padY * 2
        setFrameSize(NSSize(width: w, height: h))
        blur.frame = bounds
        tint.frame = bounds
        layer?.cornerRadius = min(h / 2, fontSize * 0.5)
        label.frame = NSRect(x: padX * 0.6, y: (h - ceil(ts.height)) / 2 - 1, width: w - padX * 1.2, height: ceil(ts.height) + 2)
        return frame.size
    }
}

@MainActor
final class RecKeystrokeOverlay {
    let window: NSPanel
    let card: RecKeystrokeCard
    private var monitors: [Any] = []
    private var hideWork: DispatchWorkItem?
    private var lastAt = Date.distantPast
    private var plainBuffer = ""
    private var lastCombo = ""
    private var comboCount = 0
    private let commandOnly = Prefs.bool(PrefKey.recKeystrokesCommandOnly)

    init(region: CGRect, dark: Bool = Prefs.bool(PrefKey.recKeystrokesDark),
         fontSize: CGFloat = CGFloat(Prefs.double(PrefKey.recKeystrokesSize)),
         top: Bool = Prefs.string(PrefKey.recKeystrokesPosition) == "top") {
        let fs = max(16, min(96, fontSize))
        card = RecKeystrokeCard(dark: dark, fontSize: fs)
        let h = fs * 2.4
        let margin = max(24, min(80, region.height * 0.07))
        let y = top ? region.maxY - h - margin : region.minY + margin
        window = RecPanels.make(frame: NSRect(x: region.minX, y: y, width: max(240, region.width), height: h))
        card.alphaValue = 0
        window.contentView?.addSubview(card)
    }

    func start() {
        window.orderFrontRegardless()
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
            return e
        }) { monitors.append(l) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        hideWork?.cancel()
        window.orderOut(nil)
    }

    /// Display text for a key event: "⇧⌘F" for shortcuts, the typed character for plain typing.
    static func describe(_ e: NSEvent) -> (text: String, plain: Bool, commandish: Bool) {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let commandish = !flags.intersection([.command, .control, .option]).isEmpty
        let key = keyName(e)
        let isSpecial = special[Int(e.keyCode)] != nil
        var mods = ""
        if flags.contains(.control) { mods += "⌃" }
        if flags.contains(.option) { mods += "⌥" }
        if flags.contains(.shift) && (commandish || isSpecial) { mods += "⇧" }
        if flags.contains(.command) { mods += "⌘" }
        let plain = !commandish && !isSpecial
        return (plain ? (e.characters ?? key) : mods + key, plain, commandish)
    }

    private func handle(_ e: NSEvent) {
        let d = Self.describe(e)
        if commandOnly && !d.commandish { return }
        let now = Date()
        let rapid = now.timeIntervalSince(lastAt) < 1.0
        lastAt = now
        let text: String
        if d.plain {
            plainBuffer = rapid && !plainBuffer.isEmpty ? plainBuffer + d.text : d.text
            if plainBuffer.count > 28 { plainBuffer = "…" + String(plainBuffer.suffix(27)) }
            lastCombo = ""; comboCount = 0
            text = plainBuffer
        } else {
            plainBuffer = ""
            if rapid && d.text == lastCombo { comboCount += 1 } else { comboCount = 1; lastCombo = d.text }
            text = comboCount > 1 ? "\(d.text)  ×\(comboCount)" : d.text
        }
        show(text)
    }

    /// Display `text` (also used by previews).
    func show(_ text: String, autoHide: Bool = true) {
        let bounds = window.contentView?.bounds ?? .zero
        let size = card.set(text, maxWidth: bounds.width - 24)
        card.setFrameOrigin(NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
        if card.alphaValue < 0.5 {
            let pop = CABasicAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.92; pop.toValue = 1; pop.duration = 0.12
            card.layer?.add(pop, forKey: "pop")
        }
        card.alphaValue = 1
        hideWork?.cancel()
        guard autoHide else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                NSAnimationContext.runAnimationGroup { $0.duration = 0.25; self.card.animator().alphaValue = 0 }
                self.plainBuffer = ""; self.comboCount = 0
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    static let special: [Int: String] = [
        36: "↩", 76: "⌤", 48: "⇥", 49: "␣", 51: "⌫", 117: "⌦", 53: "⎋",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    static func keyName(_ e: NSEvent) -> String {
        if let s = special[Int(e.keyCode)] { return s }
        let c = e.charactersIgnoringModifiers ?? ""
        return c.isEmpty ? "?" : c.uppercased()
    }
}

// MARK: - Webcam bubble (captured, draggable)

final class RecCameraView: NSView {
    var onDoubleClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?(); return }
        window?.performDrag(with: event)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}

@MainActor
final class RecCameraOverlay {
    let window: NSPanel
    /// Room around the bubble for its soft shadow.
    static let shadowMargin: CGFloat = 26
    private let root = RecCameraView()
    private let bubble = NSView()
    private var session: AVCaptureSession?
    private let region: CGRect
    private let shape: String
    private var smallFrame: NSRect
    private var expanded = false

    static func device() -> AVCaptureDevice? {
        let id = Prefs.string(PrefKey.recCameraDevice)
        if !id.isEmpty, let d = AVCaptureDevice(uniqueID: id) { return d }
        return AVCaptureDevice.default(for: .video)
    }

    /// Live camera bubble. `testImage` replaces the camera feed (previews / tests).
    init?(region: CGRect, testImage: CGImage? = nil, shape: String = Prefs.string(PrefKey.recCameraShape),
          size: CGFloat = CGFloat(Prefs.double(PrefKey.recCameraSize)),
          position: String = Prefs.string(PrefKey.recCameraPosition)) {
        self.region = region
        self.shape = shape
        let s = max(80, min(size, min(region.width, region.height) * 0.6))
        let m = Self.shadowMargin, inset: CGFloat = 20
        let left = position.hasSuffix("Left")
        let top = position.hasPrefix("top")
        let bx = left ? region.minX + inset : region.maxX - inset - s
        let by = top ? region.maxY - inset - s : region.minY + inset
        smallFrame = NSRect(x: bx - m, y: by - m, width: s + m * 2, height: s + m * 2)
        window = RecPanels.make(frame: smallFrame, clickThrough: false)

        root.frame = NSRect(origin: .zero, size: smallFrame.size)
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.layer?.shadowColor = NSColor.black.cgColor
        root.layer?.shadowOpacity = 0.35
        root.layer?.shadowRadius = 14
        root.layer?.shadowOffset = CGSize(width: 0, height: -5)
        bubble.frame = NSRect(x: m, y: m, width: s, height: s)
        bubble.autoresizingMask = [.width, .height]
        bubble.wantsLayer = true
        bubble.layer?.cornerCurve = .continuous
        bubble.layer?.masksToBounds = true
        bubble.layer?.backgroundColor = NSColor(white: 0.1, alpha: 1).cgColor
        root.addSubview(bubble)

        if let testImage {
            let l = CALayer()
            l.contents = testImage
            l.contentsGravity = .resizeAspectFill
            l.frame = bubble.bounds
            l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            bubble.layer?.addSublayer(l)
        } else {
            guard let device = Self.device(), let input = try? AVCaptureDeviceInput(device: device) else { return nil }
            let session = AVCaptureSession()
            guard session.canAddInput(input) else { return nil }
            session.beginConfiguration()
            session.sessionPreset = .high
            session.addInput(input)
            session.commitConfiguration()
            let p = AVCaptureVideoPreviewLayer(session: session)
            p.videoGravity = .resizeAspectFill
            if let conn = p.connection, conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false
                conn.isVideoMirrored = true
            }
            p.frame = bubble.bounds
            p.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            bubble.layer?.addSublayer(p)
            self.session = session
        }
        root.onDoubleClick = { [weak self] in self?.toggleExpanded() }
        window.contentView = root
        applyShape()
    }

    func show() {
        window.orderFrontRegardless()
        if let s = session {
            nonisolated(unsafe) let session = s
            DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        }
    }

    private func applyShape() {
        let b = bubble.bounds
        let r: CGFloat
        if expanded { r = 12 }
        else {
            switch shape {
            case "circle": r = min(b.width, b.height) / 2
            case "square": r = 6
            default: r = min(b.width, b.height) * 0.22   // rounded square, continuous corners
            }
        }
        bubble.layer?.cornerRadius = r
        root.layer?.shadowPath = CGPath(roundedRect: bubble.frame, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    /// Double-click: fill the recorded area (fullscreen camera) or return to the bubble.
    private func toggleExpanded() {
        let m = Self.shadowMargin
        if expanded {
            window.setFrame(smallFrame, display: true, animate: true)
        } else {
            smallFrame = window.frame
            window.setFrame(region.insetBy(dx: -m, dy: -m), display: true, animate: true)
        }
        expanded.toggle()
        applyShape()
    }

    func close() {
        if let s = session {
            nonisolated(unsafe) let session = s
            DispatchQueue.global(qos: .utility).async { session.stopRunning() }
        }
        window.orderOut(nil)
    }
}

// MARK: - Dashed border around the recorded area (not captured)

@MainActor
final class RecBorderWindow {
    let window: NSPanel

    init(region: CGRect) {
        let inset: CGFloat = 3
        let frame = region.insetBy(dx: -inset, dy: -inset)
        window = RecPanels.make(frame: frame)
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        guard let layer = window.contentView?.layer else { return }
        let rect = CGRect(origin: .zero, size: frame.size).insetBy(dx: 1.5, dy: 1.5)
        for (color, phase) in [(NSColor.black.withAlphaComponent(0.55), CGFloat(6)), (NSColor.white.withAlphaComponent(0.95), CGFloat(0))] {
            let s = CAShapeLayer()
            s.path = CGPath(rect: rect, transform: nil)
            s.fillColor = nil
            s.strokeColor = color.cgColor
            s.lineWidth = 1.5
            s.lineDashPattern = [6, 6]
            s.lineDashPhase = phase
            layer.addSublayer(s)
        }
    }

    func show() { window.orderFrontRegardless() }
    func close() { window.orderOut(nil) }
}

// MARK: - Dim everything outside the recorded area (not captured)

@MainActor
final class RecDimmer {
    private(set) var windows: [NSPanel] = []

    init(region: CGRect) {
        for s in NSScreen.screens {
            let w = RecPanels.make(frame: s.frame)
            w.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 2)
            let shape = CAShapeLayer()
            let path = CGMutablePath()
            path.addRect(CGRect(origin: .zero, size: s.frame.size))
            let hole = region.intersection(s.frame).offsetBy(dx: -s.frame.minX, dy: -s.frame.minY)
            if !hole.isNull { path.addRect(hole) }
            shape.path = path
            shape.fillRule = .evenOdd
            shape.fillColor = NSColor.black.withAlphaComponent(0.45).cgColor
            w.contentView?.layer?.addSublayer(shape)
            windows.append(w)
        }
    }

    func show() {
        for w in windows {
            w.alphaValue = 0
            w.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; w.animator().alphaValue = 1 }
        }
    }
    func close() { windows.forEach { $0.orderOut(nil) }; windows.removeAll() }
}

// MARK: - Countdown (not captured)

@MainActor
final class RecCountdown {
    let window: NSPanel
    let label = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var remaining: Int
    private var completion: (() -> Void)?

    init(seconds: Int, region: CGRect) {
        remaining = seconds
        let size = NSSize(width: 156, height: 156)
        let frame = NSRect(x: region.midX - size.width / 2, y: region.midY - size.height / 2, width: size.width, height: size.height)
        window = RecPanels.make(frame: frame)
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        let bg = Theme.hudBackground(frame: NSRect(origin: .zero, size: size), corner: 36)
        let tint = CALayer()
        tint.frame = bg.bounds
        tint.backgroundColor = NSColor(white: 0.08, alpha: 0.55).cgColor
        bg.layer?.addSublayer(tint)
        label.font = RecPanels.font(88, .bold)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 0, y: (size.height - 106) / 2 - 2, width: size.width, height: 106)
        bg.addSubview(label)
        window.contentView = bg
        set(seconds)
    }

    func set(_ n: Int) {
        label.stringValue = "\(n)"
        guard let l = label.layer else { return }
        let pop = CABasicAnimation(keyPath: "opacity")
        pop.fromValue = 0.2; pop.toValue = 1; pop.duration = 0.2
        l.add(pop, forKey: "pop")
    }

    /// Show and count down; `completion` runs once the count reaches zero (not if cancelled).
    func run(completion: @escaping () -> Void) {
        self.completion = completion
        guard remaining > 0 else { self.completion = nil; completion(); return }
        window.orderFrontRegardless()
        NSSound(named: "Tink")?.play()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        remaining -= 1
        if remaining <= 0 {
            timer?.invalidate(); timer = nil
            window.orderOut(nil)
            let c = completion; completion = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { c?() }
        } else {
            set(remaining)
            NSSound(named: "Tink")?.play()
        }
    }

    func cancel() {
        timer?.invalidate(); timer = nil
        completion = nil
        window.orderOut(nil)
    }
}

// MARK: - Floating control bar (not captured)

/// Icon button drawn with an SF Symbol; highlights on hover.
final class RecBarButton: NSButton {
    private var hovering = false { didSet { needsDisplay = true } }
    var symbol: String { didSet { needsDisplay = true } }
    var tint: NSColor = .white
    var pointSize: CGFloat = 13

    init(symbol: String, tip: String, target: AnyObject?, action: Selector) {
        self.symbol = symbol
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        self.target = target
        self.action = action
        isBordered = false
        title = ""
        toolTip = tip
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        if hovering || isHighlighted {
            NSColor.white.withAlphaComponent(isHighlighted ? 0.22 : 0.12).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        guard let img = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold)) else { return }
        let s = img.size
        let r = NSRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
        let t = tint
        NSImage(size: s, flipped: false) { rr in img.draw(in: rr); t.set(); rr.fill(using: .sourceAtop); return true }
            .draw(in: r)
    }
}

/// Red stop button: white rounded square inside a red circle.
final class RecStopButton: NSButton {
    private var hovering = false { didSet { needsDisplay = true } }
    init(target: AnyObject?, action: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        self.target = target
        self.action = action
        isBordered = false
        title = ""
        toolTip = "Stop and save (Esc)"
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        let c = bounds.insetBy(dx: 1, dy: 1)
        NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: hovering || isHighlighted ? 0.85 : 1).setFill()
        NSBezierPath(ovalIn: c).fill()
        let sq = c.width * 0.36
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: c.midX - sq / 2, y: c.midY - sq / 2, width: sq, height: sq), xRadius: 2.5, yRadius: 2.5).fill()
    }
}

/// Mic glyph + five-bar level meter.
final class RecMicMeter: NSView {
    var level: Float = 0 { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        if let mic = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Microphone")?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold)) {
            let s = mic.size
            NSImage(size: s, flipped: false) { r in mic.draw(in: r); NSColor.white.withAlphaComponent(0.75).set(); r.fill(using: .sourceAtop); return true }
                .draw(in: NSRect(x: 0, y: (bounds.height - s.height) / 2, width: s.width, height: s.height))
        }
        let bars = 5, bw: CGFloat = 2.5, gap: CGFloat = 1.8
        let x0: CGFloat = 13
        for i in 0..<bars {
            let on = level >= Float(i + 1) / Float(bars + 1)
            let h = 5 + CGFloat(i) * 2.2
            let r = NSRect(x: x0 + CGFloat(i) * (bw + gap), y: (bounds.height - h) / 2, width: bw, height: h)
            (on ? (i >= 4 ? NSColor.systemOrange : NSColor.systemGreen) : NSColor.white.withAlphaComponent(0.22)).setFill()
            NSBezierPath(roundedRect: r, xRadius: 1, yRadius: 1).fill()
        }
    }
}

@MainActor
final class RecControlBar: NSObject {
    let window: HUDPanel
    private let timeLabel = NSTextField(labelWithString: "0:00")
    private var pauseButton: RecBarButton!
    private var meter: RecMicMeter?
    var onStop: () -> Void = {}
    var onPause: () -> Void = {}
    var onRestart: () -> Void = {}
    var onCancel: () -> Void = {}

    init(showMicMeter: Bool) {
        let height: CGFloat = 44
        window = Theme.hudPanel(size: NSSize(width: 10, height: height), level: NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1))
        window.allowsKey = false
        super.init()
        window.isMovableByWindowBackground = true

        let stop = RecStopButton(target: self, action: #selector(stopTapped))
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        timeLabel.textColor = .white
        timeLabel.alignment = .left
        pauseButton = RecBarButton(symbol: "pause.fill", tip: "Pause", target: self, action: #selector(pauseTapped))
        let restart = RecBarButton(symbol: "arrow.counterclockwise", tip: "Restart", target: self, action: #selector(restartTapped))
        let trash = RecBarButton(symbol: "trash", tip: "Discard recording", target: self, action: #selector(cancelTapped))

        // Manual layout: [stop][time] | [mic meter] [pause][restart][trash]
        var x: CGFloat = 9
        stop.frame = NSRect(x: x, y: (height - 26) / 2, width: 26, height: 26); x += 26 + 8
        let timeW: CGFloat = 46
        timeLabel.frame = NSRect(x: x, y: (height - 17) / 2, width: timeW, height: 17); x += timeW + 4
        let sep = NSView(frame: NSRect(x: x, y: 12, width: 1, height: height - 24))
        sep.wantsLayer = true
        sep.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
        x += 1 + 6
        var views: [NSView] = [stop, timeLabel, sep]
        if showMicMeter {
            let m = RecMicMeter(frame: NSRect(x: x, y: (height - 16) / 2, width: 34, height: 16))
            meter = m
            views.append(m)
            x += 34 + 4
        }
        for b in [pauseButton!, restart, trash] {
            b.frame = NSRect(x: x, y: (height - 30) / 2, width: 30, height: 30)
            views.append(b)
            x += 30 + 2
        }
        let width = x + 6
        let bg = Theme.hudBackground(frame: NSRect(x: 0, y: 0, width: width, height: height), corner: 13)
        let tint = CALayer()
        tint.frame = bg.bounds
        tint.backgroundColor = NSColor(white: 0.06, alpha: 0.5).cgColor
        bg.layer?.addSublayer(tint)
        views.forEach(bg.addSubview)
        window.setFrame(NSRect(origin: window.frame.origin, size: bg.frame.size), display: false)
        window.contentView = bg
    }

    /// Place centred below the region, else above it, else inside its bottom edge, always within the screen.
    func place(region: CGRect, screen: NSScreen) {
        let vf = screen.visibleFrame
        let s = window.frame.size
        var y: CGFloat
        if region.minY - s.height - 14 >= vf.minY { y = region.minY - s.height - 14 }
        else if region.maxY + s.height + 14 <= vf.maxY { y = region.maxY + 14 }
        else { y = max(vf.minY + 14, region.minY + 24) }
        var x = region.midX - s.width / 2
        x = min(max(vf.minX + 8, x), vf.maxX - s.width - 8)
        y = min(max(vf.minY + 4, y), vf.maxY - s.height - 4)
        window.setFrameOrigin(NSPoint(x: x, y: y))
        window.orderFrontRegardless()
    }

    func setTime(_ t: TimeInterval) {
        let s = Int(t)
        timeLabel.stringValue = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }

    func setPaused(_ p: Bool) {
        pauseButton.symbol = p ? "play.fill" : "pause.fill"
        pauseButton.toolTip = p ? "Resume" : "Pause"
        timeLabel.textColor = p ? NSColor.systemYellow : .white
    }

    func setMicLevel(_ l: Float) { meter?.level = l }

    func close() { window.orderOut(nil) }

    @objc private func stopTapped() { onStop() }
    @objc private func pauseTapped() { onPause() }
    @objc private func restartTapped() { onRestart() }
    @objc private func cancelTapped() { onCancel() }
}
