import AppKit

/// Bottom timeline: ruler, zoom track (pills), filmstrip with trim handles, playhead.
final class VETimelineView: NSView {
    // Data
    var duration: Double = 1 { didSet { relayout() } }
    var zooms: [VEZoom] = [] { didSet { needsDisplay = true } }
    var selectedZoom: UUID? { didSet { needsDisplay = true } }
    var trimStart: Double = 0 { didSet { needsDisplay = true } }
    var trimEnd: Double = 1 { didSet { needsDisplay = true } }
    var playhead: Double = 0 { didSet { if oldValue != playhead { needsDisplay = true } } }
    var thumbs: [(Double, CGImage)] = [] { didSet { needsDisplay = true } }
    var thumbAspect: CGFloat = 1.6
    var defaultZoomLevel: Double = 1.5
    /// Timeline zoom 1 = fit width.
    var scale: CGFloat = 1 { didSet { relayout() } }

    // Callbacks
    var onSeek: ((Double) -> Void)?
    var onTrim: ((Double, Double, Bool) -> Void)?        // start, end, finished
    var onZooms: (([VEZoom], Bool) -> Void)?             // zooms, finished
    var onSelect: ((UUID?) -> Void)?

    // Layout constants (flipped coords)
    static let inset: CGFloat = 18
    let rulerY: CGFloat = 0, rulerH: CGFloat = 26
    let zoomY: CGFloat = 36, zoomH: CGFloat = 30
    let filmY: CGFloat = 78, filmH: CGFloat = 56
    static let height: CGFloat = 150

    private var hoverX: CGFloat?
    private enum Drag { case none, scrub, trimStart, trimEnd, move(UUID, Double, VEZoom), resizeL(UUID), resizeR(UUID), create(Double, UUID) }
    private var drag: Drag = .none
    private var downPoint: CGPoint = .zero
    private var didDrag = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var pps: CGFloat {
        let avail = max(100, (enclosingScrollView?.contentSize.width ?? bounds.width) - Self.inset * 2)
        return avail / CGFloat(max(0.1, duration)) * scale
    }
    func x(_ t: Double) -> CGFloat { Self.inset + CGFloat(t) * pps }
    func t(_ x: CGFloat) -> Double { min(duration, max(0, Double((x - Self.inset) / pps))) }

    func relayout() {
        let vis = enclosingScrollView?.contentSize.width ?? bounds.width
        let w = max(vis, CGFloat(duration) * pps + Self.inset * 2)
        setFrameSize(NSSize(width: w, height: Self.height))
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        hoverX = (p.y >= zoomY && p.y <= zoomY + zoomH) ? p.x : nil
        updateCursor(p)
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) { hoverX = nil; needsDisplay = true; NSCursor.arrow.set() }

    private func updateCursor(_ p: CGPoint) {
        if abs(p.x - x(trimStart)) < 8 || abs(p.x - x(trimEnd)) < 8, p.y >= filmY, p.y <= filmY + filmH { NSCursor.resizeLeftRight.set(); return }
        if p.y >= zoomY, p.y <= zoomY + zoomH, let z = zoomAt(p.x) {
            if abs(p.x - x(z.start)) < 7 || abs(p.x - x(z.end)) < 7 { NSCursor.resizeLeftRight.set() } else { NSCursor.openHand.set() }
            return
        }
        NSCursor.arrow.set()
    }

    private func zoomAt(_ px: CGFloat) -> VEZoom? { zooms.first { px >= x($0.start) - 4 && px <= x($0.end) + 4 } }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.11, alpha: 1).setFill(); bounds.fill()
        drawRuler()
        drawZoomTrack()
        drawFilmstrip()
        // Playhead
        let px = round(x(playhead)) + 0.5
        NSColor.systemRed.setFill()
        NSRect(x: px - 0.75, y: rulerH - 4, width: 1.5, height: filmY + filmH + 6 - rulerH).fill()
        let knob = NSBezierPath()
        knob.move(to: NSPoint(x: px - 6, y: rulerH - 12)); knob.line(to: NSPoint(x: px + 6, y: rulerH - 12))
        knob.line(to: NSPoint(x: px + 6, y: rulerH - 6)); knob.line(to: NSPoint(x: px, y: rulerH)); knob.line(to: NSPoint(x: px - 6, y: rulerH - 6))
        knob.close(); knob.fill()
    }

    private func drawRuler() {
        let steps: [Double] = (pps > 260 ? [0.5] : []) + [1, 2, 5, 10, 15, 30, 60, 120, 300]
        let step = steps.first { CGFloat($0) * pps >= 64 } ?? 600
        let attr: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                                                   .foregroundColor: NSColor.white.withAlphaComponent(0.55)]
        var t = 0.0
        while t <= duration + 0.0001 {
            let px = x(t)
            let label = step < 1 ? String(format: "%02d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) : String(format: "%02d:%02d", Int(t) / 60, Int(t) % 60)
            NSAttributedString(string: label, attributes: attr).draw(at: NSPoint(x: px - 13, y: 4))
            NSColor.white.withAlphaComponent(0.25).setFill()
            NSRect(x: px, y: rulerH - 6, width: 1, height: 6).fill()
            let minor = step / 4
            for k in 1..<4 where t + Double(k) * minor < duration {
                NSRect(x: x(t + Double(k) * minor), y: rulerH - 3, width: 1, height: 3).fill()
            }
            t += step
        }
    }

    private func drawZoomTrack() {
        let track = NSRect(x: Self.inset, y: zoomY, width: CGFloat(duration) * pps, height: zoomH)
        NSColor.white.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: track, xRadius: 7, yRadius: 7).fill()
        let hintAttr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                                                       .foregroundColor: NSColor.white.withAlphaComponent(0.45)]
        if zooms.isEmpty && hoverX == nil {
            let p = NSBezierPath(roundedRect: track.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
            p.setLineDash([4, 4], count: 2, phase: 0); p.lineWidth = 1
            NSColor.white.withAlphaComponent(0.18).setStroke(); p.stroke()
            let s = NSAttributedString(string: "+  Click or drag to add zoom", attributes: hintAttr)
            s.draw(at: NSPoint(x: track.midX - s.size().width / 2, y: track.midY - s.size().height / 2))
        }
        if let hx = hoverX, zoomAt(hx) == nil, case .none = drag {
            let w = min(CGFloat(2) * pps, track.maxX - hx)
            let r = NSRect(x: hx, y: zoomY + 2, width: max(30, w), height: zoomH - 4)
            let p = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill(); p.fill()
            p.setLineDash([4, 3], count: 2, phase: 0)
            NSColor.controlAccentColor.withAlphaComponent(0.7).setStroke(); p.stroke()
            let s = NSAttributedString(string: "+ Zoom", attributes: hintAttr)
            if r.width > s.size().width + 8 { s.draw(at: NSPoint(x: r.midX - s.size().width / 2, y: r.midY - s.size().height / 2)) }
        }
        for z in zooms {
            let r = NSRect(x: x(z.start), y: zoomY + 2, width: max(8, x(z.end) - x(z.start)), height: zoomH - 4)
            let p = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
            NSColor.controlAccentColor.setFill(); p.fill()
            if z.id == selectedZoom {
                NSColor.white.setStroke(); p.lineWidth = 2; p.stroke()
                NSColor.white.withAlphaComponent(0.85).setFill()
                NSBezierPath(roundedRect: NSRect(x: r.minX + 3, y: r.midY - 6, width: 3, height: 12), xRadius: 1.5, yRadius: 1.5).fill()
                NSBezierPath(roundedRect: NSRect(x: r.maxX - 6, y: r.midY - 6, width: 3, height: 12), xRadius: 1.5, yRadius: 1.5).fill()
            }
            let label = z.mode == .manual ? "Zoom \(Int((z.level * 100).rounded()))% · Manual" : "Zoom \(Int((z.level * 100).rounded()))%"
            let s = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white])
            if r.width > s.size().width + 14 { s.draw(at: NSPoint(x: r.midX - s.size().width / 2, y: r.midY - s.size().height / 2)) }
        }
    }

    private func drawFilmstrip() {
        let strip = NSRect(x: Self.inset, y: filmY, width: CGFloat(duration) * pps, height: filmH)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: strip, xRadius: 6, yRadius: 6).addClip()
        NSColor(white: 0.2, alpha: 1).setFill(); strip.fill()
        if !thumbs.isEmpty {
            let tw = filmH * thumbAspect
            var xx = strip.minX
            while xx < strip.maxX {
                let tt = t(xx + tw / 2)
                let img = thumbs.min { abs($0.0 - tt) < abs($1.0 - tt) }!.1
                NSImage(cgImage: img, size: .zero).draw(in: NSRect(x: xx, y: strip.minY, width: tw, height: filmH),
                                                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSColor.black.withAlphaComponent(0.35).setFill()
                NSRect(x: xx + tw - 1, y: strip.minY, width: 1, height: filmH).fill()
                xx += tw
            }
        }
        // dim outside trim
        NSColor.black.withAlphaComponent(0.62).setFill()
        NSRect(x: strip.minX, y: strip.minY, width: x(trimStart) - strip.minX, height: filmH).fill()
        NSRect(x: x(trimEnd), y: strip.minY, width: strip.maxX - x(trimEnd), height: filmH).fill()
        NSGraphicsContext.restoreGraphicsState()
        // trim frame
        let yellow = NSColor(srgbRed: 1, green: 0.8, blue: 0.1, alpha: 1)
        let a = x(trimStart), b = x(trimEnd)
        yellow.setFill()
        NSRect(x: a, y: strip.minY - 1, width: b - a, height: 3).fill()
        NSRect(x: a, y: strip.maxY - 2, width: b - a, height: 3).fill()
        for (hx, left) in [(a, true), (b, false)] {
            let r = NSRect(x: left ? hx - 10 : hx, y: strip.minY - 1, width: 11, height: filmH + 2)
            let p = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            yellow.setFill(); p.fill()
            NSColor.black.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: NSRect(x: r.midX - 1, y: r.midY - 9, width: 2, height: 18), xRadius: 1, yRadius: 1).fill()
        }
    }

    // MARK: mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(e.locationInWindow, from: nil)
        downPoint = p; didDrag = false
        if p.y >= filmY - 4, p.y <= filmY + filmH + 4 {
            if abs(p.x - x(trimStart)) < 10 { drag = .trimStart; return }
            if abs(p.x - x(trimEnd)) < 10 { drag = .trimEnd; return }
        }
        if p.y >= zoomY, p.y <= zoomY + zoomH {
            if let z = zoomAt(p.x) {
                selectedZoom = z.id; onSelect?(z.id)
                if abs(p.x - x(z.start)) < 7 { drag = .resizeL(z.id) }
                else if abs(p.x - x(z.end)) < 7 { drag = .resizeR(z.id) }
                else { drag = .move(z.id, t(p.x), z) }
                return
            }
            let start = t(p.x)
            var nz = VEZoom(start: start, end: min(duration, start + 2), level: defaultZoomLevel)
            if let next = zooms.filter({ $0.start > start }).min(by: { $0.start < $1.start }) { nz.end = min(nz.end, next.start - 0.05) }
            guard nz.end - nz.start > 0.3 else { return }
            zooms.append(nz); zooms.sort { $0.start < $1.start }
            selectedZoom = nz.id; onSelect?(nz.id)
            drag = .create(start, nz.id)
            onZooms?(zooms, false)
            return
        }
        drag = .scrub
        playhead = t(p.x); onSeek?(playhead)
    }

    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if abs(p.x - downPoint.x) > 2 { didDrag = true }
        let tt = t(p.x)
        func idx(_ id: UUID) -> Int? { zooms.firstIndex { $0.id == id } }
        func bounds(excluding id: UUID) -> (Double, Double) {
            guard let z = zooms.first(where: { $0.id == id }) else { return (0, duration) }
            let lo = zooms.filter { $0.id != id && $0.end <= z.start + 0.001 }.map(\.end).max() ?? 0
            let hi = zooms.filter { $0.id != id && $0.start >= z.end - 0.001 }.map(\.start).min() ?? duration
            return (lo, hi)
        }
        switch drag {
        case .none: return
        case .scrub: playhead = tt; onSeek?(tt)
        case .trimStart:
            trimStart = min(max(0, tt), trimEnd - 0.2); onTrim?(trimStart, trimEnd, false); playhead = trimStart; onSeek?(trimStart)
        case .trimEnd:
            trimEnd = max(min(duration, tt), trimStart + 0.2); onTrim?(trimStart, trimEnd, false); playhead = trimEnd; onSeek?(trimEnd)
        case .move(let id, let grab, let orig):
            guard let i = idx(id) else { return }
            let (lo, hi) = bounds(excluding: id)
            var s = orig.start + (tt - grab)
            s = min(max(s, lo), hi - orig.duration)
            zooms[i].start = s; zooms[i].end = s + orig.duration; onZooms?(zooms, false)
        case .resizeL(let id):
            guard let i = idx(id) else { return }
            let (lo, _) = bounds(excluding: id)
            zooms[i].start = min(max(tt, lo), zooms[i].end - 0.3); onZooms?(zooms, false)
        case .resizeR(let id), .create(_, let id):
            guard let i = idx(id) else { return }
            let (_, hi) = bounds(excluding: id)
            zooms[i].end = max(min(tt, hi), zooms[i].start + 0.3); onZooms?(zooms, false)
        }
        autoscroll(with: e)
    }

    override func mouseUp(with e: NSEvent) {
        switch drag {
        case .trimStart, .trimEnd: onTrim?(trimStart, trimEnd, true)
        case .move, .resizeL, .resizeR, .create: onZooms?(zooms, true)
        default: break
        }
        drag = .none
        needsDisplay = true
    }

    override func keyDown(with e: NSEvent) {
        if (e.keyCode == 51 || e.keyCode == 117), let id = selectedZoom {
            zooms.removeAll { $0.id == id }; selectedZoom = nil; onSelect?(nil); onZooms?(zooms, true)
            return
        }
        super.keyDown(with: e)
    }
}
