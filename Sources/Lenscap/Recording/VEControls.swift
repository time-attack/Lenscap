import AppKit

/// Retains a closure as an AppKit target.
final class VEActionBox: NSObject {
    let fn: (Any?) -> Void
    init(_ fn: @escaping (Any?) -> Void) { self.fn = fn }
    @objc func fire(_ sender: Any?) { fn(sender) }
}

/// Rail icon button (left edge).
final class VERailButton: NSButton {
    var selectedState = false { didSet { needsDisplay = true } }
    let symbol: String
    init(symbol: String, tip: String) {
        self.symbol = symbol
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        isBordered = false; title = ""; toolTip = tip
        widthAnchor.constraint(equalToConstant: 32).isActive = true
        heightAnchor.constraint(equalToConstant: 32).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        if selectedState {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        guard let img = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) else { return }
        let c = selectedState ? NSColor.white : NSColor.white.withAlphaComponent(0.55)
        let tinted = NSImage(size: img.size, flipped: false) { r in img.draw(in: r); c.set(); r.fill(using: .sourceAtop); return true }
        tinted.draw(in: NSRect(x: (bounds.width - img.size.width) / 2, y: (bounds.height - img.size.height) / 2, width: img.size.width, height: img.size.height))
    }
}

/// Large pill choice button (e.g. Natural / Smooth, Follow Cursor / Manual).
final class VEPillButton: NSButton {
    var on = false { didSet { needsDisplay = true } }
    var symbol: String? { didSet { needsDisplay = true } }
    private let label: String
    init(_ label: String) {
        self.label = label
        super.init(frame: .zero)
        isBordered = false; title = ""
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        (on ? NSColor.controlAccentColor : NSColor.white.withAlphaComponent(0.1)).withAlphaComponent((on ? 1 : 0.1) * alpha).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7).fill()
        let s = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                                                               .foregroundColor: NSColor.white.withAlphaComponent(alpha)])
        s.draw(at: NSPoint(x: (bounds.width - s.size().width) / 2, y: (bounds.height - s.size().height) / 2))
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)?.withSymbolConfiguration(.init(pointSize: 13, weight: .semibold)) {
            let tinted = NSImage(size: img.size, flipped: false) { r in img.draw(in: r); NSColor.white.set(); r.fill(using: .sourceAtop); return true }
            tinted.draw(in: NSRect(x: bounds.midX - img.size.width / 2, y: bounds.midY - img.size.height / 2, width: img.size.width, height: img.size.height))
        }
    }
}

/// Image swatch (gradients, wallpapers, colors, cursor styles).
final class VESwatch: NSButton {
    var on = false { didSet { needsDisplay = true } }
    var image_: NSImage?
    var fill: NSColor?
    var circle = false
    var dashedPlus = false
    var symbol: String?

    init(size: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        isBordered = false; title = ""
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let inner = bounds.insetBy(dx: 3, dy: 3)
        let radius: CGFloat = circle ? inner.width / 2 : 8
        let path = NSBezierPath(roundedRect: inner, xRadius: radius, yRadius: radius)
        if dashedPlus {
            path.setLineDash([3, 3], count: 2, phase: 0); NSColor.white.withAlphaComponent(0.4).setStroke(); path.stroke()
        } else if let fill {
            fill.setFill(); path.fill()
            NSColor.white.withAlphaComponent(0.15).setStroke(); path.lineWidth = 1; path.stroke()
        } else if let image_ {
            NSGraphicsContext.saveGraphicsState(); path.addClip()
            image_.draw(in: inner, from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.4)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            NSColor.white.withAlphaComponent(0.08).setFill(); path.fill()
        }
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .semibold)) {
            let tinted = NSImage(size: img.size, flipped: false) { r in img.draw(in: r); NSColor.white.withAlphaComponent(0.8).set(); r.fill(using: .sourceAtop); return true }
            tinted.draw(in: NSRect(x: bounds.midX - img.size.width / 2, y: bounds.midY - img.size.height / 2, width: img.size.width, height: img.size.height))
        }
        if on {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius + 2, yRadius: radius + 2)
            ring.lineWidth = 2; NSColor.controlAccentColor.setStroke(); ring.stroke()
        }
    }
}

/// Builds inspector rows and keeps closure targets alive.
@MainActor
final class VEFormBuilder {
    private(set) var boxes: [VEActionBox] = []
    let width: CGFloat

    init(width: CGFloat) { self.width = width }

    func target(_ fn: @escaping (Any?) -> Void) -> VEActionBox { let b = VEActionBox(fn); boxes.append(b); return b }

    func header(_ text: String, trailing: NSView? = nil) -> NSView {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 12, weight: .semibold)
        l.textColor = NSColor.white.withAlphaComponent(0.6)
        return row([l, spacer(), trailing].compactMap { $0 })
    }

    func note(_ text: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: 11)
        l.textColor = NSColor.white.withAlphaComponent(0.5)
        l.preferredMaxLayoutWidth = width
        l.widthAnchor.constraint(equalToConstant: width).isActive = true
        return l
    }

    func spacer() -> NSView {
        let v = NSView(); v.setContentHuggingPriority(.init(1), for: .horizontal); return v
    }

    func gap(_ h: CGFloat) -> NSView {
        let v = NSView(); v.heightAnchor.constraint(equalToConstant: h).isActive = true; return v
    }

    func row(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal; s.spacing = spacing; s.alignment = .centerY
        s.widthAnchor.constraint(equalToConstant: width).isActive = true
        return s
    }

    func toggle(_ title: String, _ on: Bool, enabled: Bool = true, _ change: @escaping (Bool) -> Void) -> NSView {
        let sw = NSSwitch()
        sw.controlSize = .small
        sw.state = on ? .on : .off
        sw.isEnabled = enabled
        let b = target { s in change((s as? NSSwitch)?.state == .on) }
        sw.target = b; sw.action = #selector(VEActionBox.fire(_:))
        let l = NSTextField(labelWithString: title)
        l.font = .systemFont(ofSize: 13); l.textColor = enabled ? .white : NSColor.white.withAlphaComponent(0.4)
        return row([sw, l, spacer()])
    }

    func check(_ title: String, _ on: Bool, enabled: Bool = true, _ change: @escaping (Bool) -> Void) -> NSView {
        let c = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        c.state = on ? .on : .off
        c.isEnabled = enabled
        c.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: enabled ? NSColor.white : NSColor.white.withAlphaComponent(0.4)])
        let b = target { s in change((s as? NSButton)?.state == .on) }
        c.target = b; c.action = #selector(VEActionBox.fire(_:))
        return row([c, spacer()])
    }

    /// Label + value on one line, slider below.
    func slider(_ title: String, value: Double, min lo: Double, max hi: Double, enabled: Bool = true,
                format: @escaping (Double) -> String, _ change: @escaping (Double, Bool) -> Void) -> NSView {
        let l = NSTextField(labelWithString: title)
        l.font = .systemFont(ofSize: 12, weight: .medium); l.textColor = NSColor.white.withAlphaComponent(enabled ? 0.6 : 0.3)
        let v = NSTextField(labelWithString: format(value))
        v.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold); v.textColor = NSColor.white.withAlphaComponent(enabled ? 0.85 : 0.3)
        let s = NSSlider(value: value, minValue: lo, maxValue: hi, target: nil, action: nil)
        s.isContinuous = true
        s.isEnabled = enabled
        s.controlSize = .small
        s.widthAnchor.constraint(equalToConstant: width).isActive = true
        let b = target { sender in
            guard let sl = sender as? NSSlider else { return }
            v.stringValue = format(sl.doubleValue)
            let ended = NSApp.currentEvent?.type == .leftMouseUp
            change(sl.doubleValue, ended)
        }
        s.target = b; s.action = #selector(VEActionBox.fire(_:))
        let col = NSStackView(views: [row([l, spacer(), v]), s])
        col.orientation = .vertical; col.alignment = .leading; col.spacing = 4
        return col
    }

    func pills(_ titles: [String], selected: Int, enabled: Bool = true, _ change: @escaping (Int) -> Void) -> NSView {
        var buttons: [VEPillButton] = []
        for (i, t) in titles.enumerated() {
            let p = VEPillButton(t)
            p.on = i == selected
            p.isEnabled = enabled
            let b = target { _ in for (j, q) in buttons.enumerated() { q.on = j == i }; change(i) }
            p.target = b; p.action = #selector(VEActionBox.fire(_:))
            buttons.append(p)
        }
        let s = NSStackView(views: buttons)
        s.distribution = .fillEqually; s.spacing = 8
        s.widthAnchor.constraint(equalToConstant: width).isActive = true
        return s
    }

    func button(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) -> NSView {
        let p = VEPillButton(title)
        p.isEnabled = enabled
        let b = target { _ in action() }
        p.target = b; p.action = #selector(VEActionBox.fire(_:))
        p.widthAnchor.constraint(equalToConstant: width).isActive = true
        return p
    }

    /// Wrap-around grid of fixed-size views.
    func grid(_ items: [NSView], columns: Int, spacing: CGFloat = 6) -> NSView {
        var rows: [NSView] = []
        var i = 0
        while i < items.count {
            let r = NSStackView(views: Array(items[i..<min(items.count, i + columns)]))
            r.spacing = spacing
            rows.append(r)
            i += columns
        }
        let col = NSStackView(views: rows)
        col.orientation = .vertical; col.alignment = .leading; col.spacing = spacing
        return col
    }

    func swatchAction(_ s: VESwatch, _ fn: @escaping () -> Void) {
        let b = target { _ in fn() }
        s.target = b; s.action = #selector(VEActionBox.fire(_:))
    }
}

/// Flipped document view for the inspector scroll view.
final class VEFlippedView: NSView { override var isFlipped: Bool { true } }
