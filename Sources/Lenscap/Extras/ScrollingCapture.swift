import AppKit
import ApplicationServices

/// Scrolling capture: select an area, scroll (manually or with auto-scroll) and frames are stitched live.
@MainActor
final class ScrollingCapture {
    static let shared = ScrollingCapture()
    private init() {}

    private(set) var isRunning = false
    private var selection: SelectionResult?
    private var session: ScrollStitchSession?
    private var loopTask: Task<Void, Never>?
    private var framePanel: NSPanel?
    private var controlPanel: ScrollCtlPanel?
    private var previewPanel: NSPanel?
    private var previewView: ScrollPreviewView?
    private var statusLabel: NSTextField?
    private var autoButton: NSButton?
    private var monitors: [Any] = []
    private var autoScroll = false
    private var unchangedStreak = 0
    private var pixelScale: CGFloat = 2
    private var busy = false
    private let maxLength = 40_000

    func start() {
        if isRunning { finish(save: true); return }
        guard !SelectionOverlay.isActive else { return }
        var o = SelectionOptions()
        o.mode = .area
        o.adjustable = true
        o.freeze = false
        o.actions = [SelectionAction("start", "Start Capture", "arrow.down.to.line.compact")]
        o.hint = "Drag to select the scrolling area"
        SelectionOverlay.begin(o) { [weak self] result in
            guard let self, let result else { return }
            self.begin(with: result)
        }
    }

    /// Start immediately with an existing selection (All-In-One "Scrolling" tile).
    func start(selection: SelectionResult) {
        if isRunning { finish(save: true); return }
        begin(with: selection)
    }

    // MARK: lifecycle

    private func begin(with sel: SelectionResult) {
        guard sel.rect.width >= 20, sel.rect.height >= 20 else { HUD.show("Area too small", symbol: "exclamationmark.triangle"); return }
        selection = sel
        isRunning = true
        autoScroll = false
        unchangedStreak = 0
        session = ScrollStitchSession(thumbCross: 150 * sel.screen.backingScaleFactor)
        buildUI(sel)
        installKeyMonitors()
        setStatus("Scroll slowly to capture…")
        loopTask = Task { @MainActor [weak self] in
            while let me = self, me.isRunning, !Task.isCancelled {
                let t0 = Date()
                await me.tick()
                let wait = max(0.01, 0.1 - Date().timeIntervalSince(t0))
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    private func tick() async {
        guard let sel = selection, let session, !busy else { return }
        busy = true
        defer { busy = false }
        if autoScroll && !session.isEmpty {
            postScroll(sel, axis: session.axis ?? .vertical)
            try? await Task.sleep(nanoseconds: 70_000_000)
        }
        guard isRunning,
              let frame = try? await ScreenCapturer.capture(displayID: sel.displayID, rect: sel.displayRect, showCursor: false)
        else { return }
        if session.isEmpty { pixelScale = CGFloat(frame.width) / max(1, sel.displayRect.width) }
        let (result, preview, length) = await Task.detached(priority: .userInitiated) { () -> (ScrollStitchSession.FeedResult, CGImage?, Int) in
            let r = session.feed(frame)
            let p: CGImage? = { if case .appended = r { return session.preview() }; if r == .first { return session.preview() }; return nil }()
            return (r, p, session.length)
        }.value
        guard isRunning else { return }
        if let preview { previewView?.image = preview }
        switch result {
        case .first:
            setStatus(autoScroll ? "Auto-scrolling…" : "Scroll slowly to capture…")
        case .appended:
            unchangedStreak = 0
            setStatus("\(Int(CGFloat(length) / pixelScale)) pt captured")
            if length >= maxLength { HUD.show("Maximum length reached", symbol: "ruler"); finish(save: true) }
        case .unchanged:
            unchangedStreak += 1
            if autoScroll && unchangedStreak >= 10 { finish(save: true) }   // reached the end
        case .noMatch:
            setStatus("Too fast or scrolled back · slow down")
        case .sizeMismatch:
            break
        }
    }

    func finish(save: Bool) {
        guard isRunning else { return }
        isRunning = false
        loopTask?.cancel(); loopTask = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        for p in [framePanel, previewPanel, controlPanel] as [NSPanel?] { p?.orderOut(nil) }
        framePanel = nil; previewPanel = nil; controlPanel = nil; previewView = nil; statusLabel = nil; autoButton = nil
        let s = session, scale = pixelScale
        session = nil; selection = nil
        guard save, let s, !s.isEmpty else { if save { HUD.show("Nothing captured", symbol: "xmark.circle") }; return }
        HUD.show("Stitching…", symbol: "rectangle.stack", duration: 0.8)
        Task { @MainActor in
            let image = await Task.detached(priority: .userInitiated) { s.compose() }.value
            if let image { Hub.deliver(image: image, kind: .scrolling, scale: scale) }
            else { HUD.show("Couldn't stitch capture", symbol: "exclamationmark.triangle") }
        }
    }

    // MARK: auto-scroll

    private func toggleAuto(_ on: Bool) {
        if on {
            let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            guard AXIsProcessTrustedWithOptions(opts) else {
                autoButton?.state = .off
                HUD.show("Allow Accessibility for Lenscap to auto-scroll", symbol: "hand.raised", duration: 3)
                return
            }
            if let sel = selection {
                // Scroll events go to the window under the pointer, so park it in the area (cursor isn't captured).
                CGWarpMouseCursorPosition(CGPoint(x: sel.rect.midX, y: Geometry.primaryHeight - sel.rect.midY))
                CGAssociateMouseAndMouseCursorPosition(1)
            }
            unchangedStreak = 0
            setStatus("Auto-scrolling… stops at the end")
        } else {
            setStatus("Scroll slowly to capture…")
        }
        autoScroll = on
        autoButton?.state = on ? .on : .off
    }

    private func postScroll(_ sel: SelectionResult, axis: ScrollStitchAxis) {
        let along = axis == .vertical ? sel.rect.height : sel.rect.width
        let amount = Int32(max(20, min(along * 0.35, 320)))
        let ev = axis == .vertical
            ? CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -amount, wheel2: 0, wheel3: 0)
            : CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -amount, wheel3: 0)
        guard let ev else { return }
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        ev.location = CGPoint(x: sel.rect.midX, y: Geometry.primaryHeight - sel.rect.midY)
        ev.post(tap: .cghidEventTap)
    }

    // MARK: UI

    private func setStatus(_ s: String) { statusLabel?.stringValue = s }

    private func installKeyMonitors() {
        let handler: (NSEvent) -> Bool = { [weak self] e in
            guard let self, self.isRunning else { return false }
            switch Int(e.keyCode) {
            case 53: self.finish(save: false); return true
            case 36, 76: self.finish(save: true); return true
            default: return false
            }
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { e in handler(e) ? nil : e }) { monitors.append(m) }
        // Global monitor only works with Accessibility permission; harmless otherwise.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { e in _ = handler(e) }) { monitors.append(m) }
    }

    private func makePanel(_ rect: CGRect, mouse: Bool) -> NSPanel {
        let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.ignoresMouseEvents = !mouse
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return p
    }

    private func buildUI(_ sel: SelectionResult) {
        let r = sel.rect
        let vf = sel.screen.frame

        // Dashed frame just outside the area (our windows are excluded from capture anyway).
        let fp = makePanel(r.insetBy(dx: -4, dy: -4), mouse: false)
        fp.contentView = ScrollFrameView(frame: NSRect(origin: .zero, size: fp.frame.size))
        fp.orderFrontRegardless()
        framePanel = fp

        // Live tall preview strip to the left of the area (right side if there's no room).
        let pw: CGFloat = 120, ph = min(max(r.height, 180), vf.height - 40)
        var px = r.minX - 16 - pw
        if px < vf.minX + 8 { px = r.maxX + 16 }
        if px + pw > vf.maxX - 8 { px = r.minX + 8 }
        let py = min(max(r.maxY - ph, vf.minY + 8), vf.maxY - ph - 8)
        let pp = makePanel(CGRect(x: px, y: py, width: pw, height: ph), mouse: false)
        let pv = ScrollPreviewView(frame: NSRect(x: 0, y: 0, width: pw, height: ph))
        pp.contentView = pv
        pp.hasShadow = true
        pp.orderFrontRegardless()
        previewPanel = pp
        previewView = pv

        // Pills at the bottom-centre of the area: status · Auto-scroll · Cancel · Done.
        let status = NSTextField(labelWithString: "")
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.textColor = Theme.hudSecondary
        status.lineBreakMode = .byTruncatingTail
        status.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        statusLabel = status
        let auto = ScrollPillButton(title: "Auto-scroll", symbol: "arrow.down.circle", target: self, action: #selector(autoTapped(_:)))
        auto.setButtonType(.pushOnPushOff)
        autoButton = auto
        let cancel = ScrollPillButton(title: "Cancel", symbol: nil, target: self, action: #selector(cancelTapped))
        let done = ScrollPillButton(title: "Done", symbol: nil, target: self, action: #selector(doneTapped))
        done.prominent = true
        let stack = NSStackView(views: [status, auto, cancel, done])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 7, left: 14, bottom: 7, right: 7)
        let size = stack.fittingSize
        var cy = r.minY + 16                       // inside the area, near the bottom
        if r.height < size.height + 60 { cy = r.minY - size.height - 12 }
        if cy < vf.minY + 8 { cy = r.maxY + 12 }
        let cx = min(max(r.midX - size.width / 2, vf.minX + 8), vf.maxX - size.width - 8)
        let cp = ScrollCtlPanel(contentRect: CGRect(x: cx, y: cy, width: size.width, height: size.height),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        cp.isOpaque = false; cp.backgroundColor = .clear; cp.hasShadow = true; cp.level = .statusBar
        cp.isReleasedWhenClosed = false; cp.hidesOnDeactivate = false
        cp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        cp.appearance = NSAppearance(named: .darkAqua)
        let bg = Theme.hudBackground(frame: NSRect(origin: .zero, size: size), corner: size.height / 2)
        stack.frame = bg.bounds
        bg.addSubview(stack)
        cp.contentView = bg
        cp.orderFrontRegardless()
        controlPanel = cp
    }

    @objc private func autoTapped(_ s: NSButton) { toggleAuto(s.state == .on) }
    @objc private func cancelTapped() { finish(save: false) }
    @objc private func doneTapped() { finish(save: true) }
}

/// Clickable without activating the app (so the scrolled app keeps focus).
final class ScrollCtlPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

/// Rounded pill button used on the scrolling-capture bar.
final class ScrollPillButton: NSButton {
    var prominent = false { didSet { needsDisplay = true } }
    private let symbol: String?
    private let label: String
    init(title: String, symbol: String?, target: AnyObject?, action: Selector?) {
        label = title
        self.symbol = symbol
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        self.title = ""
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize {
        let w = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width
        return NSSize(width: w + (symbol == nil ? 28 : 46), height: 28)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let on = state == .on
        let fill: NSColor = prominent || on ? Theme.accent : NSColor.white.withAlphaComponent(isHighlighted ? 0.28 : 0.16)
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        var x: CGFloat = 14
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .semibold)) {
            let t = NSImage(size: img.size, flipped: false) { r in img.draw(in: r); NSColor.white.set(); r.fill(using: .sourceAtop); return true }
            t.draw(in: NSRect(x: 12, y: (bounds.height - t.size.height) / 2, width: t.size.width, height: t.size.height))
            x = 12 + t.size.width + 6
        }
        let s = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white])
        s.draw(at: NSPoint(x: x, y: (bounds.height - s.size().height) / 2))
    }
}

private final class ScrollFrameView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 4, yRadius: 4)
        path.lineWidth = 2
        path.setLineDash([8, 4], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}

final class ScrollPreviewView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10)
        NSColor(white: 0.12, alpha: 0.92).setFill()
        box.fill()
        guard let img = image, let ctx = NSGraphicsContext.current?.cgContext else {
            let s = NSAttributedString(string: "Scroll to start", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.6)])
            s.draw(at: NSPoint(x: bounds.midX - s.size().width / 2, y: bounds.midY - 6))
            return
        }
        ctx.saveGState()
        box.addClip()
        let inner = bounds.insetBy(dx: 6, dy: 6)
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        var k = min(inner.width / iw, inner.height / ih)
        // Very tall stitches: fit width and show the newest part (bottom).
        if ih * (inner.width / iw) > inner.height * 3 { k = inner.width / iw }
        let dw = iw * k, dh = ih * k
        let rect = CGRect(x: inner.midX - dw / 2, y: dh > inner.height ? inner.minY : inner.maxY - dh, width: dw, height: dh)
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: rect)
        ctx.restoreGState()
        NSColor.white.withAlphaComponent(0.15).setStroke()
        box.lineWidth = 1
        box.stroke()
    }
}
