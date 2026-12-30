import AppKit
import UniformTypeIdentifiers

final class AnnoFlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Colour names (accessibility: Settings → Annotate → Show color names)

enum AnnoColorNames {
    private static let table: [(String, (CGFloat, CGFloat, CGFloat))] = [
        ("Black", (0, 0, 0)), ("White", (1, 1, 1)), ("Gray", (0.5, 0.5, 0.5)), ("Light Gray", (0.8, 0.8, 0.8)),
        ("Dark Gray", (0.25, 0.25, 0.25)), ("Red", (1, 0.23, 0.19)), ("Dark Red", (0.6, 0.05, 0.05)),
        ("Orange", (1, 0.58, 0)), ("Yellow", (1, 0.8, 0)), ("Gold", (0.85, 0.65, 0.13)), ("Green", (0.2, 0.78, 0.35)),
        ("Dark Green", (0.05, 0.4, 0.15)), ("Lime", (0.6, 0.9, 0.2)), ("Teal", (0.19, 0.69, 0.78)),
        ("Cyan", (0.35, 0.78, 0.98)), ("Blue", (0, 0.48, 1)), ("Navy", (0.05, 0.1, 0.4)), ("Indigo", (0.35, 0.34, 0.84)),
        ("Purple", (0.69, 0.32, 0.87)), ("Violet", (0.55, 0.36, 0.96)), ("Pink", (1, 0.18, 0.33)),
        ("Light Pink", (1, 0.7, 0.8)), ("Magenta", (0.9, 0.2, 0.7)), ("Brown", (0.6, 0.4, 0.2)), ("Beige", (0.96, 0.9, 0.78)),
    ]
    static func name(_ hex: String) -> String {
        let c = NSColor(hex: hex).usingColorSpace(.sRGB) ?? .black
        let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
        let best = table.min { a, bb in
            let da = pow(a.1.0 - r, 2) * 0.3 + pow(a.1.1 - g, 2) * 0.59 + pow(a.1.2 - b, 2) * 0.11
            let db = pow(bb.1.0 - r, 2) * 0.3 + pow(bb.1.1 - g, 2) * 0.59 + pow(bb.1.2 - b, 2) * 0.11
            return da < db
        }
        return best?.0 ?? hex
    }
}

// MARK: - Colour picker popover

@MainActor
final class AnnoSwatchButton: NSButton {
    var hex: String?
    var selectedRing = false { didSet { needsDisplay = true } }
    var rainbow = false
    var square = false
    var image2: NSImage?
    var dashedPlus = false

    init(size: CGFloat, target: AnyObject?, action: Selector?) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        self.target = target; self.action = action
        isBordered = false; title = ""
        focusRingType = .none
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let ringInset: CGFloat = square ? 0 : 3
        let r = bounds.insetBy(dx: ringInset, dy: ringInset)
        let radius: CGFloat = square ? 8 : r.width / 2
        let shape = NSBezierPath(roundedRect: square ? r.insetBy(dx: 3, dy: 3) : r, xRadius: square ? radius - 2 : radius, yRadius: square ? radius - 2 : radius)
        if dashedPlus {
            NSColor.secondaryLabelColor.withAlphaComponent(0.6).setStroke()
            shape.lineWidth = 1; shape.setLineDash([3, 3], count: 2, phase: 0); shape.stroke()
            if let p = AnnoDraw.symbol("plus", size: 11, weight: .semibold) {
                let t = AnnoDraw.tint(p, .secondaryLabelColor)
                t.draw(in: NSRect(x: bounds.midX - p.size.width / 2, y: bounds.midY - p.size.height / 2, width: p.size.width, height: p.size.height))
            }
        } else if rainbow {
            NSGraphicsContext.saveGraphicsState(); shape.addClip()
            let g = NSGradient(colors: [.systemRed, .systemYellow, .systemGreen, .systemTeal, .systemBlue, .systemPurple, .systemRed])
            g?.draw(in: shape, angle: 45)
            NSGraphicsContext.restoreGraphicsState()
        } else if let img = image2 {
            NSGraphicsContext.saveGraphicsState(); shape.addClip()
            img.draw(in: shape.bounds, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.black.withAlphaComponent(0.12).setStroke(); shape.lineWidth = 1; shape.stroke()
        } else if let hex {
            NSColor(hex: hex).setFill(); shape.fill()
            NSColor.black.withAlphaComponent(0.16).setStroke(); shape.lineWidth = 0.75; shape.stroke()
        } else {
            NSColor.secondaryLabelColor.withAlphaComponent(0.35).setStroke()
            shape.lineWidth = 1; shape.setLineDash([2, 2], count: 2, phase: 0); shape.stroke()
        }
        if selectedRing {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: square ? 9 : bounds.width / 2 - 1, yRadius: square ? 9 : bounds.width / 2 - 1)
            AnnoChromeColors.accent.setStroke(); ring.lineWidth = 2; ring.stroke()
        }
    }
}

/// Saturation (x) / brightness (y) square for the current hue.
final class AnnoSBView: NSView {
    var hue: CGFloat = 0 { didSet { needsDisplay = true } }
    var sat: CGFloat = 1 { didSet { needsDisplay = true } }
    var bri: CGFloat = 1 { didSet { needsDisplay = true } }
    var onChange: ((CGFloat, CGFloat) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState(); path.addClip()
        NSColor(hue: hue, saturation: 1, brightness: 1, alpha: 1).setFill(); bounds.fill()
        NSGradient(starting: .white, ending: NSColor.white.withAlphaComponent(0))?.draw(in: bounds, angle: 0)
        NSGradient(starting: .black, ending: NSColor.black.withAlphaComponent(0))?.draw(in: bounds, angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        let p = NSPoint(x: sat * bounds.width, y: bri * bounds.height)
        let k = NSRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)
        NSColor.white.setStroke()
        let ring = NSBezierPath(ovalIn: k); ring.lineWidth = 2; ring.stroke()
        NSColor.black.withAlphaComponent(0.3).setStroke()
        let o = NSBezierPath(ovalIn: k.insetBy(dx: -1, dy: -1)); o.lineWidth = 0.5; o.stroke()
    }
    private func track(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        sat = min(1, max(0, p.x / bounds.width)); bri = min(1, max(0, p.y / bounds.height))
        onChange?(sat, bri)
    }
    override func mouseDown(with e: NSEvent) { track(e) }
    override func mouseDragged(with e: NSEvent) { track(e) }
}

/// Horizontal colour track (hue rainbow or alpha ramp) with a round knob.
final class AnnoTrackSlider: NSView {
    enum Kind { case hue, alpha }
    let kind: Kind
    var value: CGFloat = 0 { didSet { needsDisplay = true } }
    var color: NSColor = .red { didSet { needsDisplay = true } }
    var onChange: ((CGFloat) -> Void)?
    init(kind: Kind) { self.kind = kind; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let track = bounds.insetBy(dx: 1, dy: 2)
        let path = NSBezierPath(roundedRect: track, xRadius: track.height / 2, yRadius: track.height / 2)
        NSGraphicsContext.saveGraphicsState(); path.addClip()
        if kind == .hue {
            let cols = stride(from: 0.0, through: 1.0, by: 1.0 / 6).map { NSColor(hue: $0, saturation: 1, brightness: 1, alpha: 1) }
            NSGradient(colors: cols)?.draw(in: track, angle: 0)
        } else {
            let s: CGFloat = 4
            for i in 0..<Int(track.width / s + 1) { for j in 0..<Int(track.height / s + 1) where (i + j) % 2 == 0 {
                NSColor(white: 0.8, alpha: 1).setFill()
                NSRect(x: track.minX + CGFloat(i) * s, y: track.minY + CGFloat(j) * s, width: s, height: s).fill()
            } }
            let c = color.withAlphaComponent(1)
            NSGradient(starting: c.withAlphaComponent(0), ending: c)?.draw(in: track, angle: 0)
        }
        NSGraphicsContext.restoreGraphicsState()
        let x = track.minX + value * track.width
        let k = NSRect(x: x - 7, y: bounds.midY - 7, width: 14, height: 14)
        let shadow = NSShadow(); shadow.shadowBlurRadius = 2; shadow.shadowColor = NSColor.black.withAlphaComponent(0.35); shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        NSGraphicsContext.saveGraphicsState(); shadow.set()
        NSColor.white.setFill(); NSBezierPath(ovalIn: k).fill()
        NSGraphicsContext.restoreGraphicsState()
        (kind == .hue ? NSColor(hue: value, saturation: 1, brightness: 1, alpha: 1) : color).setFill()
        NSBezierPath(ovalIn: k.insetBy(dx: 3, dy: 3)).fill()
    }
    private func track(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        value = min(1, max(0, (p.x - 1) / (bounds.width - 2)))
        onChange?(value)
    }
    override func mouseDown(with e: NSEvent) { track(e) }
    override func mouseDragged(with e: NSEvent) { track(e) }
}

@MainActor
final class AnnoPaletteController: NSViewController, NSTextFieldDelegate {
    private weak var editor: AnnoEditorController?
    static let presetColors = ["#000000", "#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#30B0C7", "#007AFF", "#AF52DE", "#FF2D55", "#FFFFFF"]
    private var presetButtons: [AnnoSwatchButton] = []
    private var myButtons: [AnnoSwatchButton] = []
    private let sb = AnnoSBView()
    private let hueSlider = AnnoTrackSlider(kind: .hue)
    private let alphaSlider = AnnoTrackSlider(kind: .alpha)
    private let preview = AnnoSwatchButton(size: 30, target: nil, action: nil)
    private let hexField = NSTextField()
    private let nameLabel = NSTextField(labelWithString: "")
    private var rgbaFields: [NSTextField] = []
    private var h: CGFloat = 0, s: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
    private var lastHex = ""

    init(editor: AnnoEditorController) {
        self.editor = editor
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = AnnoFlippedView(frame: NSRect(x: 0, y: 0, width: 344, height: 304))
        view = root
        for (i, hex) in Self.presetColors.enumerated() {
            let btn = AnnoSwatchButton(size: 24, target: self, action: #selector(pickPreset(_:)))
            btn.hex = hex; btn.tag = i
            btn.frame = NSRect(x: 12, y: 12 + CGFloat(i) * 26, width: 24, height: 24)
            btn.toolTip = AnnoColorNames.name(hex)
            root.addSubview(btn); presetButtons.append(btn)
        }
        for i in 0..<10 {
            let btn = AnnoSwatchButton(size: 24, target: self, action: #selector(pickMine(_:)))
            btn.tag = i
            btn.frame = NSRect(x: 42, y: 12 + CGFloat(i) * 26, width: 24, height: 24)
            let m = NSMenu()
            let rm = NSMenuItem(title: "Remove from My Colors", action: #selector(removeMine(_:)), keyEquivalent: "")
            rm.target = self; rm.tag = i
            m.addItem(rm)
            btn.menu = m
            root.addSubview(btn); myButtons.append(btn)
        }
        let more = AnnoSwatchButton(size: 24, target: self, action: #selector(moreColors))
        more.rainbow = true
        more.toolTip = "System colour panel"
        more.frame = NSRect(x: 12, y: 274, width: 24, height: 24)
        root.addSubview(more)

        let divider = NSBox(frame: NSRect(x: 76, y: 10, width: 1, height: 284)); divider.boxType = .separator
        root.addSubview(divider)

        let X: CGFloat = 88, W: CGFloat = 244
        sb.frame = NSRect(x: X, y: 12, width: W, height: 118)
        sb.onChange = { [weak self] s, b in self?.s = s; self?.b = b; self?.commit() }
        root.addSubview(sb)
        hueSlider.frame = NSRect(x: X, y: 140, width: W - 40, height: 16)
        hueSlider.onChange = { [weak self] v in self?.h = v; self?.commit() }
        alphaSlider.frame = NSRect(x: X, y: 162, width: W - 40, height: 16)
        alphaSlider.onChange = { [weak self] v in self?.a = v; self?.commit() }
        preview.frame = NSRect(x: X + W - 32, y: 144, width: 30, height: 30)
        [hueSlider, alphaSlider, preview].forEach(root.addSubview)

        hexField.frame = NSRect(x: X, y: 188, width: W - 36, height: 22)
        hexField.alignment = .center
        hexField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        hexField.bezelStyle = .roundedBezel
        hexField.delegate = self
        hexField.target = self; hexField.action = #selector(hexEntered)
        root.addSubview(hexField)
        let drop = AnnoPillButton(kind: .pill, symbol: "eyedropper", tip: "Pick a colour from the screen", target: self, action: #selector(sample))
        drop.translatesAutoresizingMaskIntoConstraints = true
        drop.frame = NSRect(x: X + W - 28, y: 186, width: 28, height: 26)
        root.addSubview(drop)
        nameLabel.frame = NSRect(x: X, y: 212, width: W - 36, height: 14)
        nameLabel.alignment = .center
        nameLabel.font = .systemFont(ofSize: 10)
        nameLabel.textColor = .secondaryLabelColor
        root.addSubview(nameLabel)

        let fw: CGFloat = (W - 18) / 4
        for (i, cap) in ["R", "G", "B", "Alpha"].enumerated() {
            let f = NSTextField()
            f.frame = NSRect(x: X + CGFloat(i) * (fw + 6), y: 228, width: fw, height: 22)
            f.alignment = .center
            f.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            f.bezelStyle = .roundedBezel
            f.tag = i
            f.delegate = self
            f.target = self; f.action = #selector(rgbaEntered(_:))
            root.addSubview(f); rgbaFields.append(f)
            let l = NSTextField(labelWithString: cap)
            l.font = .systemFont(ofSize: 9); l.textColor = .secondaryLabelColor; l.alignment = .center
            l.frame = NSRect(x: f.frame.minX, y: 251, width: fw, height: 12)
            root.addSubview(l)
        }
        let add = AnnoPillButton(kind: .accent, symbol: "plus", text: "Add to My Colors", target: self, action: #selector(addCurrent))
        add.translatesAutoresizingMaskIntoConstraints = true
        add.frame = NSRect(x: X, y: 270, width: W, height: 26)
        root.addSubview(add)
        reload()
    }

    /// Refresh from the editor's current colour (keeps hue stable for greys).
    func reload() {
        guard isViewLoaded, let hex = editor?.colorHex else { return }
        if hex.uppercased() != lastHex.uppercased() {
            let c = NSColor(hex: hex).usingColorSpace(.sRGB) ?? .red
            var hh: CGFloat = 0, ss: CGFloat = 0, bb: CGFloat = 0, aa: CGFloat = 0
            c.getHue(&hh, saturation: &ss, brightness: &bb, alpha: &aa)
            if ss > 0.01 && bb > 0.01 { h = hh }
            s = ss; b = bb; a = aa
            lastHex = hex
        }
        syncControls()
    }

    private var current: NSColor { NSColor(hue: h, saturation: s, brightness: b, alpha: a) }

    private func syncControls() {
        let c = current.usingColorSpace(.sRGB) ?? current
        sb.hue = h; sb.sat = s; sb.bri = b
        hueSlider.value = h
        alphaSlider.value = a; alphaSlider.color = c
        preview.hex = c.hexString; preview.needsDisplay = true
        if hexField.currentEditor() == nil { hexField.stringValue = c.hexString }
        let vals = [Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)), Int(round(a * 100))]
        for (i, f) in rgbaFields.enumerated() where f.currentEditor() == nil { f.stringValue = "\(vals[i])" }
        nameLabel.isHidden = !AnnoSettings.showColorNames
        nameLabel.stringValue = AnnoColorNames.name(c.hexString)
        let cur = c.hexString.uppercased()
        for btn in presetButtons { btn.selectedRing = btn.hex?.uppercased() == cur }
        let mine = Array(AnnoDefaults.favoriteColors.prefix(10))
        for (i, btn) in myButtons.enumerated() {
            btn.hex = i < mine.count ? mine[i] : nil
            btn.selectedRing = btn.hex?.uppercased() == cur
            btn.toolTip = btn.hex.map { AnnoSettings.showColorNames ? AnnoColorNames.name($0) : $0 } ?? "Empty · use “Add to My Colors”"
            btn.needsDisplay = true
        }
    }

    private func commit() {
        let hex = (current.usingColorSpace(.sRGB) ?? current).hexString
        lastHex = hex
        editor?.setColor(hex)
        syncControls()
    }

    private func adopt(_ hex: String) {
        lastHex = ""
        editor?.setColor(hex)
        reload()
    }

    @objc private func pickPreset(_ btn: AnnoSwatchButton) { if let hx = btn.hex { adopt(hx) } }
    @objc private func pickMine(_ btn: AnnoSwatchButton) {
        if let hx = btn.hex { adopt(hx) } else { addCurrent() }
    }
    @objc private func removeMine(_ mi: NSMenuItem) {
        var favs = AnnoDefaults.favoriteColors
        guard mi.tag < favs.count else { return }
        favs.remove(at: mi.tag)
        AnnoDefaults.favoriteColors = favs
        syncControls()
    }
    @objc private func addCurrent() {
        let hex = (current.usingColorSpace(.sRGB) ?? current).hexString
        var favs = AnnoDefaults.favoriteColors.filter { $0.uppercased() != hex.uppercased() }
        favs.insert(hex, at: 0)
        AnnoDefaults.favoriteColors = Array(favs.prefix(10))
        syncControls()
    }
    @objc private func sample() { editor?.sampleScreenColor() }
    @objc private func moreColors() { editor?.openColorPanel() }
    @objc private func hexEntered() {
        var t = hexField.stringValue.trimmingCharacters(in: .whitespaces)
        if !t.hasPrefix("#") { t = "#" + t }
        let digits = t.dropFirst()
        guard digits.count == 6 || digits.count == 8, digits.allSatisfy({ $0.isHexDigit }) else { NSSound.beep(); syncControls(); return }
        adopt(t.uppercased())
    }
    @objc private func rgbaEntered(_ f: NSTextField) {
        let c = current.usingColorSpace(.sRGB) ?? current
        var r = c.redComponent, g = c.greenComponent, bl = c.blueComponent, al = a
        let v = CGFloat(Int(f.stringValue) ?? 0)
        switch f.tag {
        case 0: r = min(255, max(0, v)) / 255
        case 1: g = min(255, max(0, v)) / 255
        case 2: bl = min(255, max(0, v)) / 255
        default: al = min(100, max(0, v)) / 100
        }
        adopt(NSColor(srgbRed: r, green: g, blue: bl, alpha: al).hexString)
    }
}

// MARK: - Background tool sidebar

@MainActor
final class AnnoBackgroundPanel: NSView {
    static let width: CGFloat = 256
    private weak var editor: AnnoEditorController?
    var onVisibilityChange: ((Bool) -> Void)?

    private let docView = AnnoFlippedView()
    private var tiles: [String: AnnoSwatchButton] = [:]
    private var noneButton: AnnoPillButton!
    private var sliders: [String: NSSlider] = [:]
    private var valueLabels: [String: NSTextField] = [:]
    private var alignButtons: [AnnoSwatchButton] = []
    private var ratioPopup: NSPopUpButton!
    private var balanceBox: NSButton!
    private var presetPopup: NSPopUpButton!
    private var expanded = false

    static let plainColors = ["#000000", "#FFFFFF", "#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#007AFF", "#AF52DE",
                              "#3A3A3C", "#E5E5EA", "#FFB3AE", "#FFD29A", "#FFE999", "#A8E6B4", "#9CC9FF", "#D9B8F0"]

    init(editor: AnnoEditorController) {
        self.editor = editor
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 600))
        let fx = NSVisualEffectView()
        fx.material = .sidebar
        fx.blendingMode = .withinWindow
        fx.translatesAutoresizingMaskIntoConstraints = false
        addSubview(fx)
        let divider = NSBox(); divider.boxType = .separator; divider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(divider)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = docView
        addSubview(scroll)
        NSLayoutConstraint.activate([
            fx.leadingAnchor.constraint(equalTo: leadingAnchor), fx.trailingAnchor.constraint(equalTo: trailingAnchor),
            fx.topAnchor.constraint(equalTo: topAnchor), fx.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor), divider.topAnchor.constraint(equalTo: topAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor), divider.widthAnchor.constraint(equalToConstant: 1),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func label(_ s: String, _ x: CGFloat, _ y: CGFloat, w: CGFloat = 120) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: 11, weight: .medium)
        l.textColor = .secondaryLabelColor
        l.frame = NSRect(x: x, y: y, width: w, height: 14)
        docView.addSubview(l)
        return l
    }

    private func rebuild() {
        docView.subviews.forEach { $0.removeFromSuperview() }
        tiles.removeAll(); sliders.removeAll(); valueLabels.removeAll(); alignButtons.removeAll()
        let X: CGFloat = 14, W: CGFloat = Self.width - 28
        var y: CGFloat = 12

        presetPopup = NSPopUpButton(frame: NSRect(x: X, y: y, width: W - 32, height: 24), pullsDown: true)
        presetPopup.controlSize = .small
        presetPopup.font = .systemFont(ofSize: 12)
        docView.addSubview(presetPopup)
        let plus = AnnoPillButton(kind: .pill, symbol: "plus", tip: "Save current background as a preset", target: self, action: #selector(savePreset))
        plus.translatesAutoresizingMaskIntoConstraints = true
        plus.frame = NSRect(x: X + W - 26, y: y, width: 26, height: 24)
        docView.addSubview(plus)
        reloadPresets()
        y += 34

        noneButton = AnnoPillButton(kind: .secondary, text: "None", target: self, action: #selector(pickNone))
        noneButton.translatesAutoresizingMaskIntoConstraints = true
        noneButton.frame = NSRect(x: X, y: y, width: W, height: 28)
        docView.addSubview(noneButton)
        y += 40

        _ = label("Gradients", X, y)
        let more = NSButton(title: expanded ? "Show less ⌃" : "Show more ⌄", target: self, action: #selector(toggleExpanded))
        more.isBordered = false
        more.font = .systemFont(ofSize: 11)
        more.contentTintColor = .secondaryLabelColor
        more.alignment = .right
        more.frame = NSRect(x: X + W - 90, y: y - 2, width: 90, height: 18)
        docView.addSubview(more)
        y += 20
        let order = AnnoFill.gridOrder.filter { $0 < AnnoFill.all.count }
        let shown = expanded ? order : Array(order.prefix(10))
        let tile: CGFloat = 40, gap = (W - tile * 5) / 4
        for (i, idx) in shown.enumerated() {
            let b = AnnoSwatchButton(size: tile, target: self, action: #selector(pickGradient(_:)))
            b.square = true
            b.tag = idx
            b.image2 = AnnoFill.thumbnail(idx, size: NSSize(width: tile * 2, height: tile * 2))
            b.toolTip = AnnoFill.all[idx].name
            b.frame = NSRect(x: X + CGFloat(i % 5) * (tile + gap), y: y + CGFloat(i / 5) * (tile + 6), width: tile, height: tile)
            docView.addSubview(b)
            tiles["grad:\(idx)"] = b
        }
        y += CGFloat((shown.count + 4) / 5) * (tile + 6) + 8

        _ = label("Wallpapers", X, y)
        y += 20
        let wallCount = min(9, Wallpapers.builtinCount)
        var col = 0
        for i in 0..<wallCount {
            let b = AnnoSwatchButton(size: tile, target: self, action: #selector(pickWallpaper(_:)))
            b.square = true; b.tag = i
            if let cg = Wallpapers.builtin(i, size: CGSize(width: tile * 2, height: tile * 2)) {
                b.image2 = NSImage(cgImage: cg, size: NSSize(width: tile, height: tile))
            }
            b.frame = NSRect(x: X + CGFloat(col % 5) * (tile + gap), y: y + CGFloat(col / 5) * (tile + 6), width: tile, height: tile)
            docView.addSubview(b); tiles["wall:\(i)"] = b
            col += 1
        }
        if let d = editor?.background.customImage, let img = NSImage(data: d) {
            let b = AnnoSwatchButton(size: tile, target: self, action: #selector(pickCustomExisting))
            b.square = true; b.image2 = img; b.toolTip = "Your image"
            b.frame = NSRect(x: X + CGFloat(col % 5) * (tile + gap), y: y + CGFloat(col / 5) * (tile + 6), width: tile, height: tile)
            docView.addSubview(b); tiles["custom"] = b
            col += 1
        }
        let add = AnnoSwatchButton(size: tile, target: self, action: #selector(pickCustom))
        add.square = true; add.dashedPlus = true; add.toolTip = "Use your own image…"
        add.frame = NSRect(x: X + CGFloat(col % 5) * (tile + gap), y: y + CGFloat(col / 5) * (tile + 6), width: tile, height: tile)
        docView.addSubview(add)
        col += 1
        y += CGFloat((col + 4) / 5) * (tile + 6) + 8

        _ = label("Plain color", X, y)
        y += 20
        let dot: CGFloat = 22, dgap = (W - dot * 8) / 7
        for (i, hex) in Self.plainColors.enumerated() {
            let b = AnnoSwatchButton(size: dot, target: self, action: #selector(pickPlain(_:)))
            b.hex = hex; b.tag = i
            b.toolTip = AnnoColorNames.name(hex)
            b.frame = NSRect(x: X + CGFloat(i % 8) * (dot + dgap), y: y + CGFloat(i / 8) * (dot + 6), width: dot, height: dot)
            docView.addSubview(b); tiles["color:" + hex.uppercased()] = b
        }
        y += 2 * (dot + 6) + 6
        let sep = NSBox(frame: NSRect(x: X, y: y, width: W, height: 1)); sep.boxType = .separator
        docView.addSubview(sep)
        y += 12

        func slider(_ key: String, _ title: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ min: Double, _ max: Double) {
            _ = label(title, x, y, w: w - 30)
            let v = NSTextField(labelWithString: "")
            v.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            v.textColor = .tertiaryLabelColor
            v.alignment = .right
            v.frame = NSRect(x: x + w - 40, y: y, width: 40, height: 14)
            docView.addSubview(v)
            let s = NSSlider(value: min, minValue: min, maxValue: max, target: self, action: #selector(sliderMoved(_:)))
            s.identifier = NSUserInterfaceItemIdentifier(key)
            s.controlSize = .small
            s.frame = NSRect(x: x - 2, y: y + 16, width: w + 4, height: 18)
            docView.addSubview(s)
            sliders[key] = s; valueLabels[key] = v
        }
        let half = (W - 16) / 2
        slider("padding", "Padding", X, y, W, 0, 240)
        y += 44
        slider("inset", "Inset", X, y, half, 0, 60)
        balanceBox = NSButton(checkboxWithTitle: "Auto-balance", target: self, action: #selector(toggleBalance(_:)))
        balanceBox.controlSize = .small
        balanceBox.font = .systemFont(ofSize: 11)
        balanceBox.frame = NSRect(x: X + half + 16, y: y + 12, width: half, height: 20)
        docView.addSubview(balanceBox)
        y += 44
        slider("shadow", "Shadow", X, y, half, 0, 1)
        slider("radius", "Corners", X + half + 16, y, half, 0, 60)
        y += 48

        _ = label("Alignment", X, y)
        _ = label("Ratio", X + half + 16, y)
        y += 18
        for i in 0..<9 {
            let b = AnnoSwatchButton(size: 18, target: self, action: #selector(pickAlign(_:)))
            b.tag = i
            b.frame = NSRect(x: X + CGFloat(i % 3) * 22, y: y + CGFloat(i / 3) * 22, width: 18, height: 18)
            docView.addSubview(b); alignButtons.append(b)
        }
        ratioPopup = NSPopUpButton(frame: NSRect(x: X + half + 14, y: y, width: half + 2, height: 24), pullsDown: false)
        ratioPopup.controlSize = .small
        ratioPopup.font = .systemFont(ofSize: 11)
        ratioPopup.addItems(withTitles: AnnoAspect.options.map(\.0))
        ratioPopup.target = self; ratioPopup.action = #selector(pickRatio(_:))
        docView.addSubview(ratioPopup)
        y += 3 * 22 + 16

        docView.frame = NSRect(x: 0, y: 0, width: Self.width - 1, height: y)
        sync()
    }

    func sync() {
        guard let bg = editor?.background, noneButton != nil else { return }
        noneButton.isOn = false
        noneButton.text = bg.enabled ? "None" : "None  ✓"
        let key = bg.enabled ? bg.fillKey : ""
        for (k, t) in tiles { t.selectedRing = k == key }
        sliders["padding"]?.doubleValue = Double(bg.padding)
        sliders["inset"]?.doubleValue = Double(bg.inset)
        sliders["radius"]?.doubleValue = Double(bg.cornerRadius)
        sliders["shadow"]?.doubleValue = Double(bg.shadow)
        valueLabels["padding"]?.stringValue = "\(Int(bg.padding))"
        valueLabels["inset"]?.stringValue = "\(Int(bg.inset))"
        valueLabels["radius"]?.stringValue = "\(Int(bg.cornerRadius))"
        valueLabels["shadow"]?.stringValue = "\(Int(bg.shadow * 100))%"
        for b in alignButtons {
            b.hex = b.tag == bg.alignment ? AnnoChromeColors.accent.hexString : nil
            b.selectedRing = false
            b.needsDisplay = true
        }
        ratioPopup.selectItem(at: bg.aspect)
        balanceBox.state = bg.autoBalance ? .on : .off
    }

    private func update(_ coalesce: String?, _ f: (inout AnnoBackground) -> Void) {
        editor?.updateBackground(coalesce: coalesce) { bg in
            f(&bg)
            bg.enabled = true
        }
    }

    @objc private func pickNone() { editor?.updateBackground(coalesce: nil) { $0.enabled = false } }
    @objc private func toggleExpanded() { expanded.toggle(); rebuild() }
    @objc private func pickGradient(_ b: NSButton) { update(nil) { $0.fillIndex = b.tag; $0.wallpaper = nil; $0.plainColor = nil } }
    @objc private func pickWallpaper(_ b: NSButton) { update(nil) { $0.wallpaper = b.tag; $0.plainColor = nil } }
    @objc private func pickPlain(_ b: AnnoSwatchButton) { let hx = b.hex; update(nil) { $0.plainColor = hx } }
    @objc private func pickCustomExisting() { update(nil) { $0.fillIndex = -1; $0.wallpaper = nil; $0.plainColor = nil } }
    @objc private func pickAlign(_ b: NSButton) { update(nil) { $0.alignment = b.tag } }
    @objc private func pickRatio(_ p: NSPopUpButton) { update(nil) { $0.aspect = p.indexOfSelectedItem } }
    @objc private func toggleBalance(_ b: NSButton) { update(nil) { $0.autoBalance = b.state == .on } }

    @objc private func sliderMoved(_ s: NSSlider) {
        let key = s.identifier?.rawValue ?? ""
        let v = CGFloat(s.doubleValue)
        update("bg-\(key)") { bg in
            switch key {
            case "padding": bg.padding = v.rounded()
            case "inset": bg.inset = v.rounded()
            case "radius": bg.cornerRadius = v.rounded()
            case "shadow": bg.shadow = (v * 100).rounded() / 100
            default: break
            }
        }
    }

    @objc private func pickCustom() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .OK, let url = panel.url, let img = NSImage(contentsOf: url),
                  let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let maxDim = 2400
            let scaled = max(cg.width, cg.height) > maxDim
                ? ImageUtil.resize(cg, scale: CGFloat(maxDim) / CGFloat(max(cg.width, cg.height))) ?? cg : cg
            guard let data = Output.pngData(scaled) else { return }
            self?.update(nil) { $0.fillIndex = -1; $0.customImage = data; $0.wallpaper = nil; $0.plainColor = nil }
            self?.rebuild()
        }
        if let w = window { panel.beginSheetModal(for: w, completionHandler: handler) } else { handler(panel.runModal()) }
    }

    // MARK: Presets

    private func reloadPresets() {
        let m = NSMenu()
        m.addItem(withTitle: "Presets…", action: nil, keyEquivalent: "")
        let names = AnnoDefaults.presets.keys.sorted()
        if names.isEmpty {
            let e = NSMenuItem(title: "No saved presets", action: nil, keyEquivalent: ""); e.isEnabled = false
            m.addItem(e)
        }
        for n in names {
            let mi = NSMenuItem(title: n, action: #selector(applyPreset(_:)), keyEquivalent: "")
            mi.target = self; mi.representedObject = n
            m.addItem(mi)
        }
        m.addItem(.separator())
        let save = NSMenuItem(title: "Save Current as Preset…", action: #selector(savePreset), keyEquivalent: "")
        save.target = self
        m.addItem(save)
        if !names.isEmpty {
            let ren = NSMenuItem(title: "Rename", action: nil, keyEquivalent: ""), renM = NSMenu()
            let del = NSMenuItem(title: "Delete", action: nil, keyEquivalent: ""), delM = NSMenu()
            for n in names {
                let r = NSMenuItem(title: n, action: #selector(renamePreset(_:)), keyEquivalent: ""); r.target = self; r.representedObject = n
                renM.addItem(r)
                let d = NSMenuItem(title: n, action: #selector(deletePreset(_:)), keyEquivalent: ""); d.target = self; d.representedObject = n
                delM.addItem(d)
            }
            ren.submenu = renM; del.submenu = delM
            m.addItem(ren); m.addItem(del)
        }
        presetPopup.menu = m
    }

    @objc private func applyPreset(_ mi: NSMenuItem) {
        guard let name = mi.representedObject as? String, var preset = AnnoDefaults.presets[name] else { return }
        preset.enabled = true
        editor?.updateBackground(coalesce: nil) { $0 = preset }
        rebuild()
    }

    private func askName(_ title: String, initial: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = initial
        field.placeholderString = "e.g. Social post"
        a.accessoryView = field
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    @objc private func savePreset() {
        guard let bg = editor?.background, let name = askName("Save Background Preset", initial: "") else { return }
        var all = AnnoDefaults.presets
        var p = bg
        p.enabled = true
        all[name] = p
        AnnoDefaults.presets = all
        reloadPresets()
        HUD.show("Preset \"\(name)\" saved", symbol: "checkmark.circle")
    }

    @objc private func renamePreset(_ mi: NSMenuItem) {
        guard let old = mi.representedObject as? String, let new = askName("Rename Preset", initial: old), new != old else { return }
        var all = AnnoDefaults.presets
        all[new] = all.removeValue(forKey: old)
        AnnoDefaults.presets = all
        if Prefs.string(PrefKey.backgroundPreset) == old { Prefs.set(new, PrefKey.backgroundPreset) }
        reloadPresets()
    }

    @objc private func deletePreset(_ mi: NSMenuItem) {
        guard let name = mi.representedObject as? String else { return }
        var all = AnnoDefaults.presets
        all.removeValue(forKey: name)
        AnnoDefaults.presets = all
        if Prefs.string(PrefKey.backgroundPreset) == name { Prefs.set("", PrefKey.backgroundPreset) }
        reloadPresets()
    }
}

// MARK: - Public hooks (installed from main.swift)

@MainActor
enum AnnoPublic {
    static func install() {
        Hub.backgroundPresetNames = { AnnoDefaults.presets.keys.sorted() }
        Hub.applyBackgroundPreset = { image, scale, name in
            guard var bg = AnnoDefaults.presets[name] else { return nil }
            bg.enabled = true
            let s = max(scale, 0.01)
            var doc = AnnoDoc(base: image, baseSize: CGSize(width: CGFloat(image.width) / s, height: CGFloat(image.height) / s))
            doc.background = bg
            return AnnoRenderer.render(doc: doc, cache: AnnoEffectCache())
        }
        // Dock icon while editors are open (Settings → Annotate → Show Dock icon).
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { n in
            MainActor.assumeIsolated {
                guard (n.object as? NSWindow) is AnnoWindow else { return }
                AnnoPublic.updateActivationPolicy()
            }
        }
    }

    static func updateActivationPolicy(closing: NSWindow? = nil) {
        let open = NSApp.windows.contains { $0 is AnnoWindow && $0.isVisible && $0 !== closing }
        let want: NSApplication.ActivationPolicy = (open && AnnoSettings.showDockIcon) ? .regular : .accessory
        if NSApp.activationPolicy() != want {
            NSApp.setActivationPolicy(want)
            if want == .regular { NSApp.activate() }
        }
    }
}
