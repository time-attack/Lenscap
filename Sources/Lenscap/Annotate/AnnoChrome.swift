import AppKit

// MARK: - Editor chrome: compact pill buttons, tool strip, bottom-bar controls (all code-drawn, SF Symbols).

fileprivate extension NSAppearance {
    var annoIsDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

enum AnnoChromeColors {
    static let pillFill = NSColor(name: nil) { $0.annoIsDark ? NSColor(white: 1, alpha: 0.11) : NSColor(white: 1, alpha: 0.96) }
    static let pillHover = NSColor(name: nil) { $0.annoIsDark ? NSColor(white: 1, alpha: 0.18) : NSColor(white: 0.97, alpha: 1) }
    static let pillBorder = NSColor(name: nil) { $0.annoIsDark ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.10) }
    static let groupFill = NSColor(name: nil) { $0.annoIsDark ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.045) }
    static let flatHover = NSColor(name: nil) { $0.annoIsDark ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 0, alpha: 0.06) }
    static let icon = NSColor(name: nil) { $0.annoIsDark ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.12, alpha: 1) }
    static let secondary = NSColor(name: nil) { $0.annoIsDark ? NSColor(white: 1, alpha: 0.5) : NSColor(white: 0, alpha: 0.45) }
    static let canvas = NSColor(name: nil) { $0.annoIsDark ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1) : NSColor(srgbRed: 0.925, green: 0.925, blue: 0.935, alpha: 1) }
    static let accent = NSColor(srgbRed: 0.04, green: 0.48, blue: 1.0, alpha: 1)
}

@MainActor
enum AnnoDraw {
    /// Tint a (template) image with a concrete colour.
    static func tint(_ img: NSImage, _ color: NSColor) -> NSImage {
        let c = color.usingColorSpace(.sRGB) ?? color
        return NSImage(size: img.size, flipped: false) { r in
            img.draw(in: r)
            c.set()
            r.fill(using: .sourceAtop)
            return true
        }
    }

    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: name)?.withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    /// Colour dot (current colour) with a soft ring.
    static func colorDot(_ hex: String, size: CGFloat = 16) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            let c = NSColor(hex: hex)
            if c.alphaComponent < 1 {
                NSColor.white.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
                NSColor(white: 0.8, alpha: 1).setFill()
                let half = NSBezierPath(); half.move(to: NSPoint(x: r.minX, y: r.minY)); half.line(to: NSPoint(x: r.maxX, y: r.maxY))
                half.line(to: NSPoint(x: r.minX, y: r.maxY)); half.close()
                NSGraphicsContext.saveGraphicsState(); NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).addClip(); half.fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            c.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
            NSColor.black.withAlphaComponent(0.18).setStroke()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: 1.25, dy: 1.25)); ring.lineWidth = 0.75; ring.stroke()
            return true
        }
    }

    /// A short diagonal stroke whose thickness previews `width` (for the stroke-size pill & menu).
    static func strokePreview(width: CGFloat, color: NSColor, size: NSSize = NSSize(width: 18, height: 18)) -> NSImage {
        NSImage(size: size, flipped: false) { r in
            let p = NSBezierPath()
            p.move(to: NSPoint(x: r.minX + 3, y: r.minY + 3))
            p.line(to: NSPoint(x: r.maxX - 3, y: r.maxY - 3))
            p.lineWidth = max(1, min(size.height * 0.45, width * 0.45 + 0.8))
            p.lineCapStyle = .round
            (color.usingColorSpace(.sRGB) ?? color).setStroke()
            p.stroke()
            return true
        }
    }

    static func wideStrokePreview(width: CGFloat, color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 44, height: 16), flipped: false) { r in
            let p = NSBezierPath()
            p.move(to: NSPoint(x: r.minX + 4, y: r.midY)); p.line(to: NSPoint(x: r.maxX - 4, y: r.midY))
            p.lineWidth = max(1, min(14, width * 0.6)); p.lineCapStyle = .round
            (color.usingColorSpace(.sRGB) ?? color).setStroke(); p.stroke()
            return true
        }
    }

    /// Icon for an arrow style (0 classic, 1 open, 2 tapered, 3 curved).
    static func arrowStyleIcon(_ style: Int, color: NSColor, size: CGFloat = 18) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: true) { r in
            let col = color.usingColorSpace(.sRGB) ?? color
            col.setStroke(); col.setFill()
            let a = NSPoint(x: r.maxX - 3, y: r.minY + 3), b = NSPoint(x: r.minX + 3.5, y: r.maxY - 3.5)
            let shaft = NSBezierPath()
            shaft.lineCapStyle = .round
            if style == 3 {
                shaft.move(to: a); shaft.curve(to: b, controlPoint1: NSPoint(x: r.maxX - 2, y: r.midY + 3), controlPoint2: NSPoint(x: r.midX, y: r.maxY - 2))
            } else { shaft.move(to: a); shaft.line(to: b) }
            shaft.lineWidth = style == 2 ? 1 : 1.8
            shaft.stroke()
            if style == 2 {
                let t = NSBezierPath(); t.move(to: NSPoint(x: a.x - 1, y: a.y - 1)); t.line(to: NSPoint(x: b.x + 5, y: b.y - 1)); t.line(to: NSPoint(x: b.x + 1, y: b.y - 5)); t.close(); t.fill()
            }
            let head = NSBezierPath()
            head.move(to: NSPoint(x: b.x + 7.5, y: b.y)); head.line(to: b); head.line(to: NSPoint(x: b.x, y: b.y - 7.5))
            if style == 1 {
                head.lineWidth = 1.8; head.lineCapStyle = .round; head.lineJoinStyle = .round; head.stroke()
            } else { head.close(); head.fill() }
            return true
        }
    }
}

/// Compact rounded button used throughout the editor chrome.
@MainActor
final class AnnoPillButton: NSButton {
    enum Kind { case pill, flat, accent, secondary, round }
    let kind: Kind
    var symbolName: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// Drawn as-is (not tinted), e.g. colour dot / stroke preview.
    var customImage: NSImage? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// Short glyph drawn instead of a symbol (e.g. "A").
    var glyph: String? { didSet { needsDisplay = true } }
    var text: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var chevron = false { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var isOn = false { didSet { needsDisplay = true } }
    var symbolSize: CGFloat = 13
    var minWidth: CGFloat = 0
    /// When set, a click pops this menu up under the button instead of sending the action.
    var menuProvider: (() -> NSMenu?)?
    private var hovering = false { didSet { needsDisplay = true } }

    init(kind: Kind, symbol: String? = nil, text: String? = nil, chevron: Bool = false, tip: String? = nil,
         target: AnyObject? = nil, action: Selector? = nil) {
        self.kind = kind
        self.symbolName = symbol
        self.text = text
        self.chevron = chevron
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        title = ""
        toolTip = tip
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        focusRingType = .none
    }
    required init?(coder: NSCoder) { fatalError() }

    private var height: CGFloat {
        switch kind { case .round: return 30; case .flat: return 26; default: return 26 }
    }

    override var intrinsicContentSize: NSSize {
        if kind == .round { return NSSize(width: 30, height: 30) }
        if kind == .flat && text == nil && !chevron { return NSSize(width: 28, height: height) }
        var w: CGFloat = 0
        let pad: CGFloat = (text != nil && symbolName == nil && customImage == nil) ? 12 : 8
        w += pad
        if customImage != nil || symbolName != nil || glyph != nil { w += 16 }
        if let t = text {
            if w > pad { w += 5 }
            w += ceil((t as NSString).size(withAttributes: [.font: font(for: kind)]).width)
        }
        if chevron { w += 12 }
        w += pad
        return NSSize(width: max(minWidth, w), height: height)
    }

    private func font(for k: Kind) -> NSFont { .systemFont(ofSize: 12, weight: k == .accent || k == .secondary ? .medium : .regular) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if let mp = menuProvider, let m = mp() {
            isHighlighted = true
            m.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.height + 5 : -5), in: self)
            isHighlighted = false
            hovering = false
            return
        }
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius: CGFloat = kind == .round ? r.height / 2 : (kind == .flat ? 7 : 8)
        let path = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        var fg = AnnoChromeColors.icon
        switch kind {
        case .accent:
            AnnoChromeColors.accent.withAlphaComponent(isHighlighted ? 0.8 : 1).setFill(); path.fill()
            fg = .white
        case .flat:
            if isOn { AnnoChromeColors.accent.setFill(); path.fill(); fg = .white }
            else if hovering || isHighlighted { AnnoChromeColors.flatHover.setFill(); path.fill() }
        case .pill, .secondary, .round:
            if isOn { AnnoChromeColors.accent.setFill(); path.fill(); fg = .white }
            else {
                (hovering || isHighlighted ? AnnoChromeColors.pillHover : AnnoChromeColors.pillFill).setFill(); path.fill()
                AnnoChromeColors.pillBorder.setStroke(); path.lineWidth = 1; path.stroke()
            }
        }
        if !isEnabled { fg = fg.withAlphaComponent(0.35) }
        let content = intrinsicContentSize
        var x: CGFloat = (bounds.width - (content.width - 0)) / 2
        let pad: CGFloat = (text != nil && symbolName == nil && customImage == nil) ? 12 : 8
        if kind == .round || (kind == .flat && text == nil && !chevron) { x = 0 } else { x += pad }
        let iconBox: CGFloat = 16
        func iconRect(_ size: NSSize) -> NSRect {
            if kind == .round || (kind == .flat && text == nil && !chevron) {
                return NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            }
            return NSRect(x: x + (iconBox - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        }
        var drewIcon = false
        if let img = customImage {
            img.draw(in: iconRect(img.size)); drewIcon = true
        } else if let g = glyph {
            let s = NSAttributedString(string: g, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: fg])
            let sz = s.size()
            s.draw(at: NSPoint(x: iconRect(sz).minX, y: (bounds.height - sz.height) / 2)); drewIcon = true
        } else if let n = symbolName, let img = AnnoDraw.symbol(n, size: kind == .round ? 13 : symbolSize) {
            let t = AnnoDraw.tint(img, fg)
            t.draw(in: iconRect(img.size)); drewIcon = true
        }
        if drewIcon { x += iconBox }
        if let t = text {
            if drewIcon { x += 5 }
            let s = NSAttributedString(string: t, attributes: [.font: font(for: kind), .foregroundColor: fg])
            let sz = s.size()
            s.draw(at: NSPoint(x: x, y: (bounds.height - sz.height) / 2))
            x += ceil(sz.width)
        }
        if chevron, let ch = AnnoDraw.symbol("chevron.down", size: 7, weight: .bold) {
            let t = AnnoDraw.tint(ch, (kind == .accent || isOn) ? fg : AnnoChromeColors.secondary)
            let sz = ch.size
            t.draw(in: NSRect(x: bounds.width - pad - 9 + (9 - sz.width) / 2, y: (bounds.height - sz.height) / 2, width: sz.width, height: sz.height))
        }
    }
}

/// Rounded container for the tool buttons (selected tool gets the accent highlight).
@MainActor
final class AnnoToolStrip: NSView {
    private(set) var buttons: [AnnoTool: AnnoPillButton] = [:]
    let order: [AnnoTool] = [.select, .rect, .filledRect, .ellipse, .line, .arrow, .text, .pixelate, .blur, .counter, .highlighter, .pencil, .spotlight]
    var onPick: ((AnnoTool) -> Void)?

    static func symbol(for t: AnnoTool) -> String {
        switch t {
        case .select: return "cursorarrow"
        case .rect: return "square"
        case .filledRect: return "square.fill"
        case .ellipse: return "circle"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.down.left"
        case .text: return "textformat"
        case .pixelate: return "checkerboard.rectangle"
        case .blur: return "drop.halffull"
        case .counter: return "1.circle.fill"
        case .highlighter: return "highlighter"
        case .pencil: return "pencil"
        case .spotlight: return "flashlight.on.fill"
        case .crop: return "crop"
        }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.spacing = 1
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 3, bottom: 2, right: 3)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for t in order {
            let b = AnnoPillButton(kind: .flat, symbol: AnnoToolStrip.symbol(for: t), tip: t.title, target: self, action: #selector(tapped(_:)))
            if t == .text { b.symbolName = nil; b.glyph = "A" }
            b.symbolSize = 13
            b.tag = order.firstIndex(of: t)!
            buttons[t] = b
            stack.addArrangedSubview(b)
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        AnnoChromeColors.groupFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
    }

    func select(_ t: AnnoTool) { for (k, b) in buttons { b.isOn = k == t } }
    @objc private func tapped(_ b: NSButton) { onPick?(order[b.tag]) }
}

/// "Drag Me" pill: drag the rendered image into any app.
@MainActor
final class AnnoDragView: NSView, NSDraggingSource {
    weak var editor: AnnoEditorController?
    private var downEvent: NSEvent?
    private var hovering = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Drag the annotated image into any app"
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 112).isActive = true
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let p = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        (hovering ? AnnoChromeColors.pillHover : AnnoChromeColors.pillFill).setFill(); p.fill()
        AnnoChromeColors.pillBorder.setStroke(); p.lineWidth = 1; p.stroke()
        let title = NSAttributedString(string: "Drag Me", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: AnnoChromeColors.icon,
        ])
        let ts = title.size()
        title.draw(at: NSPoint(x: r.midX - ts.width / 2, y: r.midY - ts.height / 2))
        if let grip = AnnoDraw.symbol("line.3.horizontal", size: 8, weight: .semibold) {
            let t = AnnoDraw.tint(grip, AnnoChromeColors.secondary)
            let s = grip.size
            t.draw(in: NSRect(x: r.minX + 12, y: r.midY - s.height / 2, width: s.width, height: s.height))
            t.draw(in: NSRect(x: r.maxX - 12 - s.width, y: r.midY - s.height / 2, width: s.width, height: s.height))
        }
    }

    override func mouseDown(with event: NSEvent) { downEvent = event }
    override func mouseUp(with event: NSEvent) { downEvent = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let down = downEvent else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x, dy = event.locationInWindow.y - down.locationInWindow.y
        guard hypot(dx, dy) > 3, let ed = editor, let url = ed.exportTempFile() else { return }
        downEvent = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let thumb = NSImage(contentsOf: url) ?? NSImage()
        let aspect = thumb.size.width > 0 ? thumb.size.height / thumb.size.width : 0.6
        let w: CGFloat = 160, h = max(24, min(240, w * aspect))
        let p = convert(down.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), contents: thumb)
        beginDraggingSession(with: [item], event: down, source: self)
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

/// Container view whose empty areas still let the user drag the window (titlebar).
final class AnnoPassthroughView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}
