import AppKit

/// Text view used for in-place text editing. Its own glyphs are transparent; the styled annotation renders underneath.
final class AnnoTextView: NSTextView {
    var onEscape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// Clip view that keeps the canvas centred when it's smaller than the viewport.
final class AnnoCenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return r }
        let f = doc.frame
        if r.width > f.width { r.origin.x = (f.width - r.width) / 2 }
        if r.height > f.height { r.origin.y = (f.height - r.height) / 2 }
        return r
    }
}

@MainActor
final class AnnoCanvasView: NSView, NSTextViewDelegate {
    weak var editor: AnnoEditorController?
    private(set) var layout = AnnoLayout(outerSize: CGSize(width: 10, height: 10), imageOffset: .zero,
                                         contentFrame: .zero, borderColor: nil, background: nil)
    var draft: AnnoItem?
    var cropRect: CGRect?

    private enum Drag {
        case none, create
        case move(AnnoItem)
        case handle(Int, AnnoItem)
        case cropNew, cropMove(CGRect), cropHandle(Int, CGRect)
    }
    private var drag: Drag = .none
    private var dragStartImage: CGPoint = .zero
    private var dragStartWindow: CGPoint = .zero
    private var dragUndoPushed = false

    private(set) var textView: AnnoTextView?
    private(set) var editingID: UUID?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .png, .tiff, NSPasteboard.PasteboardType("public.jpeg")])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var mag: CGFloat { enclosingScrollView?.magnification ?? 1 }

    func relayout() {
        guard let ed = editor else { return }
        layout = AnnoLayout.compute(doc: ed.doc)
        if frame.size != layout.outerSize { setFrameSize(layout.outerSize) }
        needsDisplay = true
        repositionTextView()
    }

    private func imagePoint(_ e: NSEvent) -> CGPoint {
        let v = convert(e.locationInWindow, from: nil)
        return CGPoint(x: v.x - layout.imageOffset.x, y: v.y - layout.imageOffset.y)
    }

    /// Mouse movement since mouseDown in image points (stable even if the canvas re-lays out mid-drag).
    private func dragDelta(_ e: NSEvent) -> CGVector {
        CGVector(dx: (e.locationInWindow.x - dragStartWindow.x) / mag, dy: -(e.locationInWindow.y - dragStartWindow.y) / mag)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ed = editor, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let ds = (window?.backingScaleFactor ?? 2) * mag
        if layout.background == nil { drawCheckerboard(ctx) }
        var items = ed.doc.items
        if let d = draft { items.append(d) }
        AnnoRenderer.drawDocument(doc: ed.doc, layout: layout, items: items, ctx: ctx, ds: ds, cache: ed.cache)

        ctx.saveGState()
        ctx.translateBy(x: layout.imageOffset.x, y: layout.imageOffset.y)
        if ed.tool == .crop, let cr = cropRect {
            drawCrop(cr, ctx: ctx, base: CGRect(origin: .zero, size: ed.doc.baseSize))
        } else if let sel = ed.selectedItem, draft == nil {
            drawSelection(sel, ctx: ctx)
        }
        ctx.restoreGState()
    }

    private func drawCheckerboard(_ ctx: CGContext) {
        guard let ed = editor else { return }
        let base = CGRect(origin: layout.imageOffset, size: ed.doc.baseSize)
        let all = CGRect(origin: .zero, size: layout.outerSize)
        guard all != base.integral else { return }
        ctx.saveGState()
        let s: CGFloat = 8
        ctx.setFillColor(NSColor(white: 0.85, alpha: 1).cgColor)
        ctx.fill(all)
        ctx.setFillColor(NSColor(white: 0.72, alpha: 1).cgColor)
        var y: CGFloat = 0
        var row = 0
        while y < all.height {
            var x: CGFloat = (row % 2 == 0) ? 0 : s
            while x < all.width { ctx.fill(CGRect(x: x, y: y, width: s, height: s)); x += s * 2 }
            y += s; row += 1
        }
        ctx.restoreGState()
    }

    private func drawSelection(_ it: AnnoItem, ctx: CGContext) {
        let m = mag
        let accent = NSColor.controlAccentColor.cgColor
        ctx.saveGState()
        if editingID != it.id || it.kind != .text {
            let b = AnnoRenderer.bounds(it).insetBy(dx: -3 / m, dy: -3 / m)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1 / m)
            ctx.setLineDash(phase: 0, lengths: [4 / m, 3 / m])
            ctx.stroke(b)
            ctx.setLineDash(phase: 0, lengths: [])
        }
        let hs = AnnoRenderer.handles(it)
        if it.kind == .arrow, it.style == 3, hs.count == 3 {
            ctx.setStrokeColor(accent.copy(alpha: 0.6) ?? accent)
            ctx.setLineWidth(1 / m)
            ctx.setLineDash(phase: 0, lengths: [3 / m, 3 / m])
            ctx.move(to: it.p1); ctx.addLine(to: hs[2]); ctx.addLine(to: it.p2); ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }
        let r = 4.5 / m
        for (i, h) in hs.enumerated() {
            let rect = CGRect(x: h.x - r, y: h.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(it.kind == .arrow && i == 2 ? accent : NSColor.white.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(accent); ctx.setLineWidth(1.5 / m); ctx.strokeEllipse(in: rect)
        }
        ctx.restoreGState()
    }

    private func drawCrop(_ cr: CGRect, ctx: CGContext, base: CGRect) {
        let m = mag
        let area = CGRect(x: -layout.imageOffset.x, y: -layout.imageOffset.y, width: layout.outerSize.width, height: layout.outerSize.height)
        ctx.saveGState()
        ctx.addRect(area); ctx.addRect(cr)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(0.75 / m)
        for i in 1...2 {
            let x = cr.minX + cr.width * CGFloat(i) / 3, y = cr.minY + cr.height * CGFloat(i) / 3
            ctx.move(to: CGPoint(x: x, y: cr.minY)); ctx.addLine(to: CGPoint(x: x, y: cr.maxY))
            ctx.move(to: CGPoint(x: cr.minX, y: y)); ctx.addLine(to: CGPoint(x: cr.maxX, y: y))
        }
        ctx.strokePath()
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5 / m)
        ctx.stroke(cr)
        // corner brackets
        let L = min(18 / m, cr.width / 3, cr.height / 3)
        ctx.setLineWidth(4 / m)
        ctx.setLineCap(.square)
        let corners: [(CGPoint, CGFloat, CGFloat)] = [(CGPoint(x: cr.minX, y: cr.minY), 1, 1), (CGPoint(x: cr.maxX, y: cr.minY), -1, 1),
                                                      (CGPoint(x: cr.maxX, y: cr.maxY), -1, -1), (CGPoint(x: cr.minX, y: cr.maxY), 1, -1)]
        for (p, sx, sy) in corners {
            ctx.move(to: CGPoint(x: p.x + sx * L, y: p.y)); ctx.addLine(to: p); ctx.addLine(to: CGPoint(x: p.x, y: p.y + sy * L))
        }
        ctx.strokePath()
        for (i, h) in cropHandles(cr).enumerated() where i % 2 == 1 {
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: h.x - 5 / m, y: h.y - 2 / m, width: 10 / m, height: 4 / m).insetBy(dx: (i == 3 || i == 7) ? 3 / m : 0, dy: (i == 3 || i == 7) ? -3 / m : 0))
        }
        ctx.restoreGState()
        if let s = editor?.doc.pixelScale {
            let label = NSAttributedString(string: "\(Int((cr.width * s).rounded())) × \(Int((cr.height * s).rounded()))",
                                           attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12 / m, weight: .semibold),
                                                        .foregroundColor: NSColor.white])
            let sz = label.size()
            let pad = 6 / m
            var r = CGRect(x: cr.midX - sz.width / 2 - pad, y: cr.maxY + 8 / m, width: sz.width + pad * 2, height: sz.height + pad)
            if r.maxY > area.maxY { r.origin.y = cr.maxY - r.height - 8 / m }
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil))
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.7).cgColor)
            ctx.fillPath()
            ctx.restoreGState()
            label.draw(at: CGPoint(x: r.minX + pad, y: r.minY + pad / 2))
        }
    }

    private func cropHandles(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY),
         CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    // MARK: Mouse

    private func topItem(at p: CGPoint, kinds: Set<AnnoKind>? = nil) -> AnnoItem? {
        guard let ed = editor else { return nil }
        let tol = 5 / mag
        return ed.doc.items.reversed().first { (kinds == nil || kinds!.contains($0.kind)) && AnnoRenderer.hitTest($0, p, tol: tol) }
    }

    override func mouseDown(with e: NSEvent) {
        guard let ed = editor else { return }
        if textView != nil {
            endTextEditing()
            if ed.tool == .text { return }
        }
        window?.makeFirstResponder(self)
        let p = imagePoint(e)
        dragStartImage = p
        dragStartWindow = e.locationInWindow
        dragUndoPushed = false
        drag = .none

        if ed.tool == .crop { cropMouseDown(p); needsDisplay = true; return }

        if let sel = ed.selectedItem,
           let i = AnnoRenderer.handles(sel).firstIndex(where: { AnnoGeo.dist($0, p) <= 8 / mag }) {
            drag = .handle(i, sel)
            return
        }

        switch ed.tool {
        case .select:
            if let hit = topItem(at: p) {
                ed.select(hit.id)
                if e.clickCount >= 2, hit.kind == .text { beginTextEditing(hit.id); return }
                drag = .move(hit)
            } else {
                ed.select(nil)
            }
        case .text:
            if let hit = topItem(at: p, kinds: [.text]) {
                ed.select(hit.id)
                if e.clickCount >= 2 || ed.selectedID == hit.id { beginTextEditing(hit.id) }
                drag = .move(hit)
                return
            }
            var it = ed.newItem(kind: .text)
            it.p1 = CGPoint(x: p.x - AnnoText.padding(it).width, y: p.y - it.fontSize * 0.6 - AnnoText.padding(it).height)
            ed.addItem(it)
            beginTextEditing(it.id)
        case .counter:
            if let hit = topItem(at: p, kinds: [.counter]) {
                ed.select(hit.id); drag = .move(hit); return
            }
            var it = ed.newItem(kind: .counter)
            it.p1 = p
            it.number = ed.nextCounterNumber
            ed.addItem(it)
            if let added = ed.selectedItem { drag = .move(added); dragUndoPushed = true }
        default:
            guard let kind = ed.tool.kind else { return }
            if let sel = ed.selectedItem, AnnoRenderer.hitTest(sel, p, tol: 4 / mag) { drag = .move(sel); return }
            if let hit = topItem(at: p, kinds: [kind]) { ed.select(hit.id); drag = .move(hit); return }
            var it = ed.newItem(kind: kind)
            it.p1 = p; it.p2 = p
            if kind == .pencil || kind == .highlighter { it.points = [p] }
            draft = it
            drag = .create
            ed.select(nil)
        }
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        guard let ed = editor else { return }
        let p = imagePoint(e)
        let shift = e.modifierFlags.contains(.shift)
        let dv = dragDelta(e)
        switch drag {
        case .none:
            return
        case .create:
            guard var d = draft else { return }
            switch d.kind {
            case .pencil:
                d.points.append(p)
            case .highlighter:
                if shift {
                    let a = d.points[0]
                    var b = AnnoGeo.snap45(from: a, to: p)
                    if abs(b.y - a.y) < abs(b.x - a.x) * 0.2 { b.y = a.y }
                    d.points = [a, b]
                } else { d.points.append(p) }
            case .line, .arrow:
                d.p2 = shift ? AnnoGeo.snap45(from: d.p1, to: p) : p
            default:
                d.p2 = shift ? AnnoGeo.square(from: d.p1, to: p) : p
            }
            draft = d
        case .move(let orig):
            pushUndoOnce()
            var m = orig
            var dx = dv.dx, dy = dv.dy
            if shift { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            m.translate(dx, dy)
            ed.replaceItem(m)
        case .handle(let i, let orig):
            pushUndoOnce()
            var m = orig
            if orig.kind.isRectLike {
                var r = AnnoRenderer.resize(orig.rect, handle: i, dx: dv.dx, dy: dv.dy)
                if shift || orig.kind == .image, orig.rect.height > 0, [0, 2, 4, 6].contains(i) {
                    let ratio = orig.rect.width / orig.rect.height
                    let h = r.width / ratio
                    if [0, 2].contains(i) { r.origin.y = r.maxY - h }
                    r.size.height = h
                }
                m.p1 = r.origin
                m.p2 = CGPoint(x: r.maxX, y: r.maxY)
            } else {
                if orig.kind == .arrow, orig.style == 3, m.control == nil { m.control = AnnoGeo.defaultControl(orig.p1, orig.p2) }
                switch i {
                case 0: m.p1 = shift ? AnnoGeo.snap45(from: orig.p2, to: AnnoGeo.offset(orig.p1, dv.dx, dv.dy)) : AnnoGeo.offset(orig.p1, dv.dx, dv.dy)
                case 1: m.p2 = shift ? AnnoGeo.snap45(from: orig.p1, to: AnnoGeo.offset(orig.p2, dv.dx, dv.dy)) : AnnoGeo.offset(orig.p2, dv.dx, dv.dy)
                default:
                    let c = orig.control ?? AnnoGeo.defaultControl(orig.p1, orig.p2)
                    m.control = AnnoGeo.offset(c, dv.dx, dv.dy)
                }
            }
            ed.replaceItem(m)
        case .cropNew:
            cropRect = constrainCrop(AnnoGeo.rect(dragStartImage, p), anchorHandle: nil, fromStart: dragStartImage, current: p)
        case .cropMove(let orig):
            let base = CGRect(origin: .zero, size: ed.doc.baseSize)
            var r = orig.offsetBy(dx: dv.dx, dy: dv.dy)
            r.origin.x = min(max(r.minX, base.minX), base.maxX - r.width)
            r.origin.y = min(max(r.minY, base.minY), base.maxY - r.height)
            cropRect = r
        case .cropHandle(let i, let orig):
            cropRect = constrainCrop(AnnoRenderer.resize(orig, handle: i, dx: dv.dx, dy: dv.dy), anchorHandle: i, fromStart: nil, current: nil)
        }
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        guard let ed = editor else { return }
        defer { drag = .none; needsDisplay = true }
        switch drag {
        case .create:
            guard var d = draft else { return }
            draft = nil
            switch d.kind {
            case .pencil, .highlighter:
                if d.points.count == 1 { d.points.append(AnnoGeo.offset(d.points[0], 0.01, 0)) }
                if d.points.count > 2 {
                    d.points = AnnoSettings.smoothDrawing
                        ? AnnoGeo.chaikin(AnnoGeo.simplify(d.points, eps: 0.9), iterations: 2)
                        : AnnoGeo.simplify(d.points, eps: 0.3)
                }
                if d.kind == .highlighter, AnnoSettings.highlighterSmartSize {
                    AnnoTextLines.snapHighlighter(&d, doc: ed.doc)
                }
            default:
                guard AnnoGeo.dist(d.p1, d.p2) >= 3 else { return }
                if d.kind == .arrow, AnnoSettings.inverseArrow != e.modifierFlags.contains(.option) {
                    swap(&d.p1, &d.p2)
                }
                if d.kind == .arrow, d.style == 3, d.control == nil { d.control = AnnoGeo.defaultControl(d.p1, d.p2) }
            }
            ed.addItem(d)
        case .cropNew:
            if let r = cropRect, r.width < 3 || r.height < 3 { cropRect = CGRect(origin: .zero, size: ed.doc.baseSize) }
        default:
            break
        }
    }

    private func pushUndoOnce() {
        guard !dragUndoPushed else { return }
        dragUndoPushed = true
        editor?.pushUndo()
    }

    // MARK: Crop

    func beginCrop() {
        guard let ed = editor else { return }
        endTextEditing()
        cropRect = CGRect(origin: .zero, size: ed.doc.baseSize)
        if let r = cropRatio { cropRect = constrainCrop(cropRect!, anchorHandle: 4, fromStart: nil, current: nil, ratio: r) }
        needsDisplay = true
    }

    var cropRatio: CGFloat? {
        guard let ed = editor else { return nil }
        let opt = AnnoAspect.cropOptions[max(0, min(AnnoAspect.cropOptions.count - 1, ed.cropAspect))].1
        if opt == -1 { return ed.doc.baseSize.width / max(1, ed.doc.baseSize.height) }
        return opt
    }

    func applyCropRatioChange() {
        guard let cr = cropRect else { return }
        cropRect = constrainCrop(cr, anchorHandle: 4, fromStart: nil, current: nil)
        needsDisplay = true
    }

    private func cropMouseDown(_ p: CGPoint) {
        guard let cr = cropRect else { cropRect = CGRect(origin: .zero, size: editor?.doc.baseSize ?? .zero); return }
        if let i = cropHandles(cr).firstIndex(where: { AnnoGeo.dist($0, p) <= 10 / mag }) { drag = .cropHandle(i, cr); return }
        if cr.contains(p) { drag = .cropMove(cr); return }
        drag = .cropNew
        cropRect = CGRect(origin: p, size: .zero)
    }

    private func constrainCrop(_ input: CGRect, anchorHandle: Int?, fromStart: CGPoint?, current: CGPoint?, ratio forced: CGFloat? = nil) -> CGRect {
        guard let ed = editor else { return input }
        let base = CGRect(origin: .zero, size: ed.doc.baseSize)
        var r = input
        let snap = 10 / mag
        // Snap edges to the image edges.
        if abs(r.minX - base.minX) < snap { r.size.width += r.minX - base.minX; r.origin.x = base.minX }
        if abs(r.minY - base.minY) < snap { r.size.height += r.minY - base.minY; r.origin.y = base.minY }
        if abs(r.maxX - base.maxX) < snap { r.size.width = base.maxX - r.minX }
        if abs(r.maxY - base.maxY) < snap { r.size.height = base.maxY - r.minY }
        r = r.intersection(base)
        if r.isNull { return input }
        if let ratio = forced ?? cropRatio, ratio > 0 {
            let edgeVertical = anchorHandle == 1 || anchorHandle == 5
            var w = r.width, h = r.height
            if edgeVertical { w = h * ratio } else { h = w / ratio }
            if w > base.width { w = base.width; h = w / ratio }
            if h > base.height { h = base.height; w = h * ratio }
            var x = r.minX, y = r.minY
            if let s = fromStart, let c = current {
                x = c.x < s.x ? s.x - w : s.x
                y = c.y < s.y ? s.y - h : s.y
            } else if let a = anchorHandle {
                if [0, 6, 7].contains(a) { x = r.maxX - w }
                if [0, 1, 2].contains(a) { y = r.maxY - h }
            }
            x = min(max(x, base.minX), base.maxX - w)
            y = min(max(y, base.minY), base.maxY - h)
            r = CGRect(x: x, y: y, width: w, height: h)
        }
        return r
    }

    // MARK: Text editing

    func beginTextEditing(_ id: UUID) {
        guard let ed = editor, let it = ed.item(id), it.kind == .text else { return }
        if editingID != nil { endTextEditing() }
        ed.pushUndo()
        editingID = id
        ed.select(id)
        let tv = AnnoTextView(frame: NSRect(x: 0, y: 0, width: 50, height: it.fontSize * 1.3))
        tv.delegate = self
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: 100_000, height: 100_000)
        tv.isHorizontallyResizable = true
        tv.isVerticallyResizable = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.font = AnnoText.font(it)
        tv.textColor = .clear
        tv.typingAttributes = [.font: AnnoText.font(it), .foregroundColor: NSColor.clear]
        tv.insertionPointColor = AnnoText.caretColor(it)
        tv.string = it.text
        tv.onEscape = { [weak self] in self?.endTextEditing() }
        addSubview(tv)
        textView = tv
        repositionTextView()
        window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: (it.text as NSString).length, length: 0))
        needsDisplay = true
    }

    func refreshTextStyle() {
        guard let tv = textView, let id = editingID, let it = editor?.item(id) else { return }
        tv.font = AnnoText.font(it)
        tv.typingAttributes = [.font: AnnoText.font(it), .foregroundColor: NSColor.clear]
        tv.insertionPointColor = AnnoText.caretColor(it)
        repositionTextView()
    }

    func repositionTextView() {
        guard let tv = textView, let id = editingID, let it = editor?.item(id) else { return }
        let f = AnnoText.frame(it), pad = AnnoText.padding(it), cs = AnnoText.contentSize(it)
        tv.frame = CGRect(x: f.minX + pad.width + layout.imageOffset.x, y: f.minY + pad.height + layout.imageOffset.y,
                          width: max(cs.width + it.fontSize, 40), height: max(cs.height, it.fontSize * 1.2))
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = textView, let id = editingID, var it = editor?.item(id) else { return }
        it.text = tv.string
        editor?.replaceItem(it)
        repositionTextView()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { endTextEditing(); return true }
        return false
    }

    func endTextEditing() {
        guard let tv = textView, let id = editingID else { return }
        textView = nil
        editingID = nil
        tv.delegate = nil
        tv.removeFromSuperview()
        if let it = editor?.item(id), it.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            editor?.removeItem(id)
        }
        window?.makeFirstResponder(self)
        editor?.selectionChanged()
        needsDisplay = true
    }

    // MARK: Keyboard

    override func keyDown(with e: NSEvent) {
        guard let ed = editor else { return }
        let flags = e.modifierFlags.intersection([.command, .control, .option])
        if ed.tool == .crop {
            switch Int(e.keyCode) {
            case 36, 76: ed.applyCrop(); return
            case 53: ed.cancelCrop(); return
            default: break
            }
        }
        switch Int(e.keyCode) {
        case 51, 117:
            ed.deleteSelected(); return
        case 53:
            if ed.selectedID != nil { ed.select(nil) } else if ed.tool != .select { ed.setTool(.select) }
            return
        case 36, 76:
            if let s = ed.selectedItem, s.kind == .text { beginTextEditing(s.id) }
            return
        case 123, 124, 125, 126:
            guard var s = ed.selectedItem else { return }
            let step: CGFloat = e.modifierFlags.contains(.shift) ? 10 : 1
            ed.pushUndo(coalesce: "nudge-\(s.id)")
            switch Int(e.keyCode) {
            case 123: s.translate(-step, 0)
            case 124: s.translate(step, 0)
            case 125: s.translate(0, step)
            default: s.translate(0, -step)
            }
            ed.replaceItem(s)
            return
        default: break
        }
        if flags.isEmpty, let ch = e.charactersIgnoringModifiers?.lowercased().first,
           let t = AnnoTool.allCases.first(where: { $0.key == ch }) {
            ed.setTool(t)
            return
        }
        super.keyDown(with: e)
    }

    // MARK: Drag & drop (combine images)

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingSource is AnnoDragView { return [] }
        if projectURL(from: sender.draggingPasteboard) != nil { return .copy }
        return NSImage.canInit(with: sender.draggingPasteboard) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let u = projectURL(from: sender.draggingPasteboard) { Annotator.openProject(url: u); return true }
        guard let ed = editor, let img = NSImage(pasteboard: sender.draggingPasteboard) else { return false }
        let v = convert(sender.draggingLocation, from: nil)
        ed.addImageAnnotation(img, center: CGPoint(x: v.x - layout.imageOffset.x, y: v.y - layout.imageOffset.y))
        return true
    }

    private func projectURL(from pb: NSPasteboard) -> URL? {
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else { return nil }
        return urls.first { $0.pathExtension.lowercased() == "lenscap" }
    }

    func visibleImageCenter() -> CGPoint {
        let v = visibleRect
        return CGPoint(x: v.midX - layout.imageOffset.x, y: v.midY - layout.imageOffset.y)
    }
}
