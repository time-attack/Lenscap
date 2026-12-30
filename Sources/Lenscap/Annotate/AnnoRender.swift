import AppKit
import CoreImage

// MARK: - Geometry helpers (no operators/extensions to avoid cross-module collisions)

enum AnnoGeo {
    static func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
    static func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    static func offset(_ p: CGPoint, _ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: p.x + dx, y: p.y + dy) }
    static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    static func snap45(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        let step = CGFloat.pi / 4
        let ang = (atan2(dy, dx) / step).rounded() * step
        return CGPoint(x: a.x + cos(ang) * len, y: a.y + sin(ang) * len)
    }

    static func square(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let s = max(abs(dx), abs(dy))
        return CGPoint(x: a.x + (dx < 0 ? -s : s), y: a.y + (dy < 0 ? -s : s))
    }

    static func defaultControl(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        let m = mid(a, b)
        return CGPoint(x: m.x - (b.y - a.y) * 0.25, y: m.y + (b.x - a.x) * 0.25)
    }

    static func segDist(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let l2 = dx * dx + dy * dy
        if l2 == 0 { return dist(p, a) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
        return dist(p, CGPoint(x: a.x + t * dx, y: a.y + t * dy))
    }

    /// Ramer-Douglas-Peucker simplification.
    static func simplify(_ pts: [CGPoint], eps: CGFloat) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        let a = pts[0], b = pts[pts.count - 1]
        var maxD: CGFloat = 0, idx = 0
        for i in 1..<(pts.count - 1) {
            let d = segDist(pts[i], a, b)
            if d > maxD { maxD = d; idx = i }
        }
        if maxD > eps {
            let l = simplify(Array(pts[0...idx]), eps: eps)
            let r = simplify(Array(pts[idx...]), eps: eps)
            return Array(l.dropLast()) + r
        }
        return [a, b]
    }

    /// Chaikin corner cutting.
    static func chaikin(_ pts: [CGPoint], iterations: Int) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        var p = pts
        for _ in 0..<iterations {
            var out = [p[0]]
            for i in 0..<(p.count - 1) {
                let a = p[i], b = p[i + 1]
                out.append(CGPoint(x: 0.75 * a.x + 0.25 * b.x, y: 0.75 * a.y + 0.25 * b.y))
                out.append(CGPoint(x: 0.25 * a.x + 0.75 * b.x, y: 0.25 * a.y + 0.75 * b.y))
            }
            out.append(p[p.count - 1])
            p = out
        }
        return p
    }

    static func smoothPath(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let f = pts.first else { return path }
        path.move(to: f)
        if pts.count == 1 { path.addLine(to: CGPoint(x: f.x + 0.01, y: f.y)); return path }
        if pts.count == 2 { path.addLine(to: pts[1]); return path }
        for i in 1..<(pts.count - 1) {
            path.addQuadCurve(to: mid(pts[i], pts[i + 1]), control: pts[i])
        }
        path.addLine(to: pts[pts.count - 1])
        return path
    }

    static func luminance(_ c: NSColor) -> CGFloat {
        let s = c.usingColorSpace(.sRGB) ?? c
        return 0.299 * s.redComponent + 0.587 * s.greenComponent + 0.114 * s.blueComponent
    }

    /// Draw a CGImage into a top-left-origin (flipped) context.
    static func drawImage(_ img: CGImage, in r: CGRect, ctx: CGContext, quality: CGInterpolationQuality = .high) {
        ctx.saveGState()
        ctx.interpolationQuality = quality
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
        ctx.restoreGState()
    }

    static func drawAspectFill(_ img: CGImage, in r: CGRect, ctx: CGContext) {
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let k = max(r.width / iw, r.height / ih)
        let dw = iw * k, dh = ih * k
        ctx.saveGState()
        ctx.clip(to: r)
        drawImage(img, in: CGRect(x: r.midX - dw / 2, y: r.midY - dh / 2, width: dw, height: dh), ctx: ctx)
        ctx.restoreGState()
    }

    static func cgImage(from data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

struct AnnoRNG {
    var state: UInt32
    init(_ seed: UInt32) { state = seed == 0 ? 0x9E3779B9 : seed }
    mutating func next() -> UInt32 {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        return state
    }
}

// MARK: - Text

@MainActor
enum AnnoText {
    static let styleNames = ["Plain", "Outline", "Shadow", "Pill", "Card", "Hollow", "Code"]

    static func font(_ it: AnnoItem) -> NSFont {
        it.style == 6 ? .monospacedSystemFont(ofSize: it.fontSize, weight: .semibold)
                      : .systemFont(ofSize: it.fontSize, weight: .bold)
    }

    static func padding(_ it: AnnoItem) -> CGSize {
        switch it.style {
        case 3, 4, 6: return CGSize(width: (it.fontSize * 0.45).rounded(), height: (it.fontSize * 0.22).rounded())
        case 1, 5: return CGSize(width: (it.fontSize * 0.12).rounded(), height: (it.fontSize * 0.06).rounded())
        default: return .zero
        }
    }

    static func contentSize(_ it: AnnoItem) -> CGSize {
        var s = it.text.isEmpty ? " " : it.text
        if s.hasSuffix("\n") { s += " " }
        let r = NSAttributedString(string: s, attributes: [.font: font(it)])
            .boundingRect(with: CGSize(width: 100_000, height: 100_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(r.width) + 2, height: ceil(r.height))
    }

    static func frame(_ it: AnnoItem) -> CGRect {
        let c = contentSize(it), p = padding(it)
        return CGRect(x: it.p1.x, y: it.p1.y, width: c.width + p.width * 2, height: c.height + p.height * 2)
    }

    static func caretColor(_ it: AnnoItem) -> NSColor {
        switch it.style {
        case 3: return AnnoGeo.luminance(it.nsColor) > 0.7 ? .black : .white
        case 6: return .white
        default: return it.nsColor
        }
    }

    static func draw(_ it: AnnoItem, ctx: CGContext, ds: CGFloat) {
        let f = frame(it), pad = padding(it)
        let content = f.insetBy(dx: pad.width, dy: pad.height)
        let fnt = font(it)
        let color = it.nsColor
        let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let text = it.text
        func str(_ attrs: [NSAttributedString.Key: Any]) {
            guard !text.isEmpty else { return }
            NSAttributedString(string: text, attributes: attrs).draw(with: content, options: opts, context: nil)
        }
        let radius = min(f.height / 2, it.fontSize * 0.42)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        switch it.style {
        case 1:
            let outline: NSColor = AnnoGeo.luminance(color) > 0.8 ? .black : .white
            str([.font: fnt, .strokeColor: outline, .strokeWidth: 22])
            str([.font: fnt, .foregroundColor: color])
        case 2:
            ctx.setShadow(offset: CGSize(width: 0, height: -2 * ds), blur: 8 * ds, color: NSColor.black.withAlphaComponent(0.75).cgColor)
            str([.font: fnt, .foregroundColor: color])
        case 3:
            ctx.addPath(CGPath(roundedRect: f, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.setFillColor(color.cgColor)
            ctx.fillPath()
            str([.font: fnt, .foregroundColor: AnnoGeo.luminance(color) > 0.7 ? NSColor.black : NSColor.white])
        case 4:
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -2 * ds), blur: 10 * ds, color: NSColor.black.withAlphaComponent(0.3).cgColor)
            ctx.addPath(CGPath(roundedRect: f, cornerWidth: radius * 0.6, cornerHeight: radius * 0.6, transform: nil))
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
            str([.font: fnt, .foregroundColor: AnnoGeo.luminance(color) > 0.85 ? NSColor.black : color])
        case 5:
            str([.font: fnt, .strokeColor: color, .strokeWidth: 6])
        case 6:
            let r6 = it.fontSize * 0.25
            ctx.addPath(CGPath(roundedRect: f, cornerWidth: r6, cornerHeight: r6, transform: nil))
            ctx.setFillColor(NSColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 0.9).cgColor)
            ctx.fillPath()
            str([.font: fnt, .foregroundColor: AnnoGeo.luminance(color) < 0.3 ? NSColor.white : color])
        default:
            str([.font: fnt, .foregroundColor: color])
        }
    }
}

// MARK: - Caches (blur / pixelate effects, decoded images)

@MainActor
final class AnnoEffectCache {
    private var effects: [String: CGImage] = [:]
    private var images: [UUID: CGImage] = [:]
    private var bgImages: [Int: CGImage] = [:]
    static let ci = CIContext(options: [.cacheIntermediates: false])

    func image(for it: AnnoItem) -> CGImage? {
        if let c = images[it.id] { return c }
        guard let d = it.imageData, let img = AnnoGeo.cgImage(from: d) else { return nil }
        images[it.id] = img
        return img
    }

    func backgroundImage(_ data: Data) -> CGImage? {
        let k = data.hashValue
        if let c = bgImages[k] { return c }
        guard let img = AnnoGeo.cgImage(from: data) else { return nil }
        if bgImages.count > 4 { bgImages.removeAll() }
        bgImages[k] = img
        return img
    }

    /// Returns the processed pixels for a blur/pixelate item and the image-point rect to draw them in.
    func effect(for it: AnnoItem, doc: AnnoDoc) -> (CGImage, CGRect)? {
        let s = doc.pixelScale
        let bounds = CGRect(origin: .zero, size: doc.baseSize)
        let r = it.rect.intersection(bounds)
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        let full = CGRect(x: 0, y: 0, width: doc.base.width, height: doc.base.height)
        let px = CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s).integral.intersection(full)
        guard px.width >= 1, px.height >= 1 else { return nil }
        let drawRect = CGRect(x: px.minX / s, y: px.minY / s, width: px.width / s, height: px.height / s)
        let key = "\(doc.baseID)|\(it.kind.rawValue)|\(it.style)|\(it.width)|\(it.seed)|\(px)"
        if let c = effects[key] { return (c, drawRect) }

        var out: CGImage?
        if it.kind == .pixelate {
            let block = max(3, Int((max(2, it.width * 2.2) * s).rounded()))
            if let crop = doc.base.cropping(to: px) { out = AnnoEffectCache.pixelate(crop, block: block, seed: it.seed, jitter: 16) }
        } else {
            let sigma = max(4, it.width * 2.2) * s
            let margin = CGFloat(Int(sigma * 2.5))
            let ext = px.insetBy(dx: -margin, dy: -margin).intersection(full).integral
            if var src = doc.base.cropping(to: ext) {
                if it.style == 1, let p = AnnoEffectCache.pixelate(src, block: max(4, Int(sigma * 0.9)), seed: it.seed, jitter: 28) {
                    src = p
                }
                if let b = AnnoEffectCache.blur(src, sigma: sigma) {
                    out = b.cropping(to: CGRect(x: px.minX - ext.minX, y: px.minY - ext.minY, width: px.width, height: px.height))
                }
            }
        }
        guard let result = out else { return nil }
        if effects.count > 80 { effects.removeAll() }
        effects[key] = result
        return (result, drawRect)
    }

    /// Block-average pixelation with seeded per-block noise so the original can't be recovered by re-averaging.
    static func pixelate(_ img: CGImage, block: Int, seed: UInt32, jitter: Int) -> CGImage? {
        let w = img.width, h = img.height
        let sw = max(1, (w + block - 1) / block), sh = max(1, (h + block - 1) / block)
        guard let sctx = ImageUtil.context(width: sw, height: sh) else { return nil }
        sctx.interpolationQuality = .medium
        sctx.draw(img, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        if jitter > 0, let data = sctx.data {
            let bpr = sctx.bytesPerRow
            let p = data.bindMemory(to: UInt8.self, capacity: bpr * sh)
            var rng = AnnoRNG(seed)
            for y in 0..<sh {
                for x in 0..<sw {
                    let i = y * bpr + x * 4
                    let a = Int(p[i + 3])
                    let d = Int(rng.next() % UInt32(jitter * 2 + 1)) - jitter
                    for c in 0..<3 {
                        let v = Int(p[i + c]) + d + Int(rng.next() % 9) - 4
                        p[i + c] = UInt8(max(0, min(a, v)))
                    }
                }
            }
        }
        guard let small = sctx.makeImage(), let out = ImageUtil.context(width: w, height: h) else { return nil }
        out.interpolationQuality = .none
        out.draw(small, in: CGRect(x: 0, y: CGFloat(h - sh * block), width: CGFloat(sw * block), height: CGFloat(sh * block)))
        return out.makeImage()
    }

    static func blur(_ img: CGImage, sigma: CGFloat) -> CGImage? {
        let extent = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        let ci = CIImage(cgImage: img).clampedToExtent().applyingGaussianBlur(sigma: Double(sigma)).cropped(to: extent)
        return AnnoEffectCache.ci.createCGImage(ci, from: extent)
    }
}

// MARK: - Layout (background, padding, alignment)

struct AnnoLayout {
    var outerSize: CGSize
    /// Add to image-point coordinates to get canvas (outer) coordinates.
    var imageOffset: CGPoint
    /// Where the screenshot content sits in canvas coordinates.
    var contentFrame: CGRect
    var borderColor: NSColor?
    var background: AnnoBackground?

    @MainActor
    static func compute(doc: AnnoDoc) -> AnnoLayout {
        let baseRect = CGRect(origin: .zero, size: doc.baseSize)
        var content = baseRect
        let expandAll = AnnoSettings.autoExpandCanvas
        for it in doc.items where it.kind == .image || (expandAll && it.kind != .spotlight) {
            content = content.union(it.kind == .image ? it.rect : AnnoRenderer.bounds(it).insetBy(dx: -4, dy: -4))
        }
        content = content.integral
        let bg = doc.background
        guard bg.enabled else {
            return AnnoLayout(outerSize: content.size, imageOffset: CGPoint(x: -content.minX, y: -content.minY),
                              contentFrame: CGRect(origin: .zero, size: content.size), borderColor: nil, background: nil)
        }
        var border: NSColor?
        if bg.autoBalance, content == baseRect.integral {
            let info = AnnoEdges.info(doc)
            if let m = info.margins {
                let inner = CGRect(x: m.l, y: m.t, width: baseRect.width - m.l - m.r, height: baseRect.height - m.t - m.b)
                if inner.width > 4, inner.height > 4 {
                    let avg = (m.l + m.r + m.t + m.b) / 4
                    content = inner.insetBy(dx: -avg, dy: -avg).integral
                    border = info.color
                }
            }
        }
        if bg.inset > 0 {
            content = content.insetBy(dx: -bg.inset, dy: -bg.inset).integral
            border = border ?? AnnoEdges.info(doc).color
        }
        let pad = bg.padding
        var outer = CGSize(width: content.width + pad * 2, height: content.height + pad * 2)
        if let ratio = AnnoAspect.ratio(bg.aspect) {
            if outer.width / outer.height < ratio { outer.width = outer.height * ratio } else { outer.height = outer.width / ratio }
        }
        outer = CGSize(width: ceil(outer.width), height: ceil(outer.height))
        let col = bg.alignment % 3, row = bg.alignment / 3
        let x: CGFloat = col == 0 ? pad : (col == 1 ? (outer.width - content.width) / 2 : outer.width - pad - content.width)
        let y: CGFloat = row == 0 ? pad : (row == 1 ? (outer.height - content.height) / 2 : outer.height - pad - content.height)
        let cf = CGRect(x: x.rounded(), y: y.rounded(), width: content.width, height: content.height)
        return AnnoLayout(outerSize: outer, imageOffset: CGPoint(x: cf.minX - content.minX, y: cf.minY - content.minY),
                          contentFrame: cf, borderColor: border, background: bg)
    }
}

/// Detects a uniform border colour around the screenshot (for Auto Balance and Inset).
@MainActor
enum AnnoEdges {
    struct Margins { let l: CGFloat; let r: CGFloat; let t: CGFloat; let b: CGFloat }
    struct Info { let color: NSColor; let margins: Margins? }
    private static var cache: [UUID: Info] = [:]

    static func info(_ doc: AnnoDoc) -> Info {
        if let c = cache[doc.baseID] { return c }
        let i = compute(doc)
        cache[doc.baseID] = i
        return i
    }

    private static func compute(_ doc: AnnoDoc) -> Info {
        let base = doc.base
        let k = min(1.0, 1200.0 / CGFloat(max(base.width, base.height)))
        let w = max(1, Int(CGFloat(base.width) * k)), h = max(1, Int(CGFloat(base.height) * k))
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return Info(color: .white, margins: nil) }
        let c0 = (Int(buf[0]), Int(buf[1]), Int(buf[2]), Int(buf[3]))
        let a = max(1, CGFloat(c0.3))
        let color = c0.3 == 0 ? NSColor.white
            : NSColor(srgbRed: CGFloat(c0.0) / a, green: CGFloat(c0.1) / a, blue: CGFloat(c0.2) / a, alpha: 1)
        func same(_ x: Int, _ y: Int) -> Bool {
            let i = (y * w + x) * 4
            return abs(Int(buf[i]) - c0.0) <= 12 && abs(Int(buf[i + 1]) - c0.1) <= 12
                && abs(Int(buf[i + 2]) - c0.2) <= 12 && abs(Int(buf[i + 3]) - c0.3) <= 12
        }
        var top = 0
        while top < h && (0..<w).allSatisfy({ same($0, top) }) { top += 1 }
        if top >= h { return Info(color: color, margins: nil) }
        var bottom = 0
        while bottom < h - top && (0..<w).allSatisfy({ same($0, h - 1 - bottom) }) { bottom += 1 }
        let rows = top..<(h - bottom)
        var left = 0
        while left < w && rows.allSatisfy({ same(left, $0) }) { left += 1 }
        var right = 0
        while right < w - left && rows.allSatisfy({ same(w - 1 - right, $0) }) { right += 1 }
        if top + bottom + left + right == 0 { return Info(color: color, margins: nil) }
        let sx = doc.baseSize.width / CGFloat(w), sy = doc.baseSize.height / CGFloat(h)
        return Info(color: color, margins: Margins(l: CGFloat(left) * sx, r: CGFloat(right) * sx, t: CGFloat(top) * sy, b: CGFloat(bottom) * sy))
    }
}

// MARK: - Renderer

@MainActor
enum AnnoRenderer {
    /// Draws the whole document into `ctx`, whose user space is canvas points with a top-left origin.
    /// `ds` = device pixels per canvas point (for shadows, which ignore the CTM).
    static func drawDocument(doc: AnnoDoc, layout: AnnoLayout, items: [AnnoItem], ctx: CGContext, ds: CGFloat, cache: AnnoEffectCache) {
        let outer = CGRect(origin: .zero, size: layout.outerSize)
        ctx.saveGState()
        var layered = false
        if let bg = layout.background {
            ctx.saveGState()
            ctx.clip(to: outer)
            if let c = bg.plainColor {
                ctx.setFillColor(NSColor(hex: c).cgColor); ctx.fill(outer)
            } else if let w = bg.wallpaper, let img = AnnoWallpaperCache.image(w, size: outer.size) {
                AnnoGeo.drawAspectFill(img, in: outer, ctx: ctx)
            } else if bg.fillIndex < 0, let d = bg.customImage, let img = cache.backgroundImage(d) {
                AnnoGeo.drawAspectFill(img, in: outer, ctx: ctx)
            } else {
                AnnoFill.all[max(0, min(AnnoFill.all.count - 1, bg.fillIndex))].draw(in: outer, ctx: ctx)
            }
            ctx.restoreGState()
            if bg.shadow > 0 {
                ctx.setShadow(offset: CGSize(width: 0, height: -14 * bg.shadow * ds), blur: 46 * bg.shadow * ds,
                              color: NSColor.black.withAlphaComponent(0.2 + 0.35 * bg.shadow).cgColor)
            }
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            layered = true
            let cf = layout.contentFrame
            let r = max(0, min(bg.cornerRadius, min(cf.width, cf.height) / 2 - 0.5))
            ctx.addPath(CGPath(roundedRect: cf, cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.clip()
            if let b = layout.borderColor { ctx.setFillColor(b.cgColor); ctx.fill(cf) }
        }
        ctx.translateBy(x: layout.imageOffset.x, y: layout.imageOffset.y)
        AnnoGeo.drawImage(doc.base, in: CGRect(origin: .zero, size: doc.baseSize), ctx: ctx)
        for it in items where it.kind != .spotlight {
            drawItem(it, ctx: ctx, doc: doc, ds: ds, cache: cache)
        }
        let spots = items.filter { $0.kind == .spotlight }
        if !spots.isEmpty {
            let area = CGRect(x: -layout.imageOffset.x, y: -layout.imageOffset.y, width: outer.width, height: outer.height)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.fill(area)
            ctx.setBlendMode(.clear)
            for s in spots {
                if s.style == 1 { ctx.fillEllipse(in: s.rect) } else {
                    let rr = min(8, min(s.rect.width, s.rect.height) / 2)
                    ctx.addPath(CGPath(roundedRect: s.rect, cornerWidth: rr, cornerHeight: rr, transform: nil))
                    ctx.fillPath()
                }
            }
            ctx.endTransparencyLayer()
        }
        if layered { ctx.endTransparencyLayer() }
        ctx.restoreGState()
    }

    static func drawItem(_ it: AnnoItem, ctx: CGContext, doc: AnnoDoc, ds: CGFloat, cache: AnnoEffectCache) {
        let col = it.nsColor.cgColor
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let shadowed: Set<AnnoKind> = [.arrow, .line, .rect, .filledRect, .ellipse, .pencil, .counter]
        let layered = shadowed.contains(it.kind) && AnnoSettings.shadowOnObjects
        if layered {
            ctx.setShadow(offset: CGSize(width: 0, height: -1 * ds), blur: 4 * ds, color: NSColor.black.withAlphaComponent(0.35).cgColor)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        defer { if layered { ctx.endTransparencyLayer() } }
        switch it.kind {
        case .rect:
            let r = it.rect
            let cr = min(it.width * 0.75, r.width / 2, r.height / 2)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil))
            ctx.setStrokeColor(col); ctx.setLineWidth(it.width); ctx.strokePath()
        case .filledRect:
            let r = it.rect
            let cr = min(4, r.width / 2, r.height / 2)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil))
            ctx.setFillColor(col); ctx.fillPath()
        case .ellipse:
            ctx.setStrokeColor(col); ctx.setLineWidth(it.width); ctx.strokeEllipse(in: it.rect)
        case .line:
            ctx.setStrokeColor(col); ctx.setLineWidth(it.width)
            ctx.move(to: it.p1); ctx.addLine(to: it.p2); ctx.strokePath()
        case .arrow:
            let parts = arrowParts(it)
            ctx.setStrokeColor(col); ctx.setFillColor(col)
            if let s = parts.stroke { ctx.addPath(s); ctx.setLineWidth(it.width); ctx.strokePath() }
            if let f = parts.fill {
                ctx.addPath(f); ctx.fillPath()
                ctx.addPath(f); ctx.setLineWidth(max(1, it.width * 0.35)); ctx.strokePath()
            }
        case .pencil:
            ctx.addPath(AnnoGeo.smoothPath(it.points))
            ctx.setStrokeColor(col); ctx.setLineWidth(it.width); ctx.strokePath()
        case .highlighter:
            ctx.setBlendMode(.multiply)
            ctx.addPath(AnnoGeo.smoothPath(it.points))
            ctx.setLineCap(it.points.count == 2 ? .butt : .round)
            ctx.setStrokeColor(col.copy(alpha: 0.85) ?? col); ctx.setLineWidth(it.width); ctx.strokePath()
        case .counter:
            let r = counterRadius(it)
            let c = CGRect(x: it.p1.x - r, y: it.p1.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(col); ctx.fillEllipse(in: c)
            ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineWidth(max(1.5, r * 0.11))
            ctx.strokeEllipse(in: c.insetBy(dx: r * 0.055, dy: r * 0.055))
            let s = NSAttributedString(string: "\(it.number)", attributes: [
                .font: NSFont.systemFont(ofSize: it.number > 9 ? r * 0.9 : r * 1.05, weight: .bold),
                .foregroundColor: AnnoGeo.luminance(it.nsColor) > 0.7 ? NSColor.black : NSColor.white,
            ])
            let sz = s.size()
            s.draw(at: CGPoint(x: it.p1.x - sz.width / 2, y: it.p1.y - sz.height / 2))
        case .text:
            AnnoText.draw(it, ctx: ctx, ds: ds)
        case .blur, .pixelate:
            if let (img, r) = cache.effect(for: it, doc: doc) { AnnoGeo.drawImage(img, in: r, ctx: ctx, quality: .none) }
        case .image:
            if let img = cache.image(for: it) { AnnoGeo.drawImage(img, in: it.rect, ctx: ctx) }
        case .spotlight:
            break
        }
    }

    static func counterRadius(_ it: AnnoItem) -> CGFloat { 8 + it.width * 2.2 }

    static func arrowParts(_ it: AnnoItem) -> (stroke: CGPath?, fill: CGPath?) {
        let p1 = it.p1, p2 = it.p2
        let w = it.width
        let total = AnnoGeo.dist(p1, p2)
        let L = min(max(10, w * 3.6), max(4, total * 0.6))
        let hw = L * 0.58
        let c = it.style == 3 ? (it.control ?? AnnoGeo.defaultControl(p1, p2)) : p1
        var dx = p2.x - c.x, dy = p2.y - c.y
        let len = hypot(dx, dy)
        if len < 0.01 { dx = 1; dy = 0 } else { dx /= len; dy /= len }
        let px = -dy, py = dx
        let base = CGPoint(x: p2.x - dx * L, y: p2.y - dy * L)
        let left = CGPoint(x: base.x + px * hw, y: base.y + py * hw)
        let right = CGPoint(x: base.x - px * hw, y: base.y - py * hw)
        let head = CGMutablePath()
        head.move(to: p2); head.addLine(to: left); head.addLine(to: right); head.closeSubpath()
        let shaftEnd = CGPoint(x: p2.x - dx * L * 0.6, y: p2.y - dy * L * 0.6)
        switch it.style {
        case 1:
            let sp = CGMutablePath()
            sp.move(to: p1); sp.addLine(to: p2)
            let b2 = CGPoint(x: p2.x - dx * L * 0.95, y: p2.y - dy * L * 0.95)
            sp.move(to: CGPoint(x: b2.x + px * hw * 0.95, y: b2.y + py * hw * 0.95))
            sp.addLine(to: p2)
            sp.addLine(to: CGPoint(x: b2.x - px * hw * 0.95, y: b2.y - py * hw * 0.95))
            return (sp, nil)
        case 2:
            let fp = CGMutablePath()
            let tail = w * 0.12, neck = w * 0.75
            fp.move(to: CGPoint(x: p1.x + px * tail, y: p1.y + py * tail))
            fp.addLine(to: CGPoint(x: base.x + px * neck, y: base.y + py * neck))
            fp.addLine(to: left); fp.addLine(to: p2); fp.addLine(to: right)
            fp.addLine(to: CGPoint(x: base.x - px * neck, y: base.y - py * neck))
            fp.addLine(to: CGPoint(x: p1.x - px * tail, y: p1.y - py * tail))
            fp.closeSubpath()
            return (nil, fp)
        case 3:
            let sp = CGMutablePath()
            sp.move(to: p1); sp.addQuadCurve(to: shaftEnd, control: c)
            return (sp, head)
        default:
            let sp = CGMutablePath()
            sp.move(to: p1); sp.addLine(to: shaftEnd)
            return (sp, head)
        }
    }

    /// Bounding box in image points.
    static func bounds(_ it: AnnoItem) -> CGRect {
        switch it.kind {
        case .rect, .filledRect, .ellipse, .blur, .pixelate, .spotlight, .image:
            return it.rect
        case .line:
            return it.rect.insetBy(dx: -it.width / 2, dy: -it.width / 2)
        case .arrow:
            let p = arrowParts(it)
            var r = it.rect
            if let s = p.stroke { r = r.union(s.boundingBoxOfPath) }
            if let f = p.fill { r = r.union(f.boundingBoxOfPath) }
            return r.insetBy(dx: -it.width / 2, dy: -it.width / 2)
        case .pencil, .highlighter:
            guard let f = it.points.first else { return .zero }
            var r = CGRect(origin: f, size: .zero)
            for p in it.points { r = r.union(CGRect(origin: p, size: .zero)) }
            return r.insetBy(dx: -it.width / 2, dy: -it.width / 2)
        case .text:
            return AnnoText.frame(it)
        case .counter:
            let r = counterRadius(it)
            return CGRect(x: it.p1.x - r, y: it.p1.y - r, width: r * 2, height: r * 2)
        }
    }

    static func hitTest(_ it: AnnoItem, _ p: CGPoint, tol: CGFloat) -> Bool {
        switch it.kind {
        case .line, .arrow, .pencil, .highlighter:
            let path: CGPath
            if it.kind == .line {
                let m = CGMutablePath(); m.move(to: it.p1); m.addLine(to: it.p2); path = m
            } else if it.kind == .arrow {
                let parts = arrowParts(it)
                let m = CGMutablePath()
                if let s = parts.stroke { m.addPath(s) }
                if let f = parts.fill { m.addPath(f) }
                if parts.fill != nil && it.style == 2 { return parts.fill!.contains(p) || AnnoGeo.segDist(p, it.p1, it.p2) < tol + it.width }
                path = m
            } else {
                path = AnnoGeo.smoothPath(it.points)
            }
            let stroked = path.copy(strokingWithWidth: max(it.width, 2) + tol * 2, lineCap: .round, lineJoin: .round, miterLimit: 10)
            return stroked.contains(p)
        case .ellipse:
            let r = it.rect.insetBy(dx: -tol, dy: -tol)
            return CGPath(ellipseIn: r, transform: nil).contains(p)
        default:
            return bounds(it).insetBy(dx: -tol, dy: -tol).contains(p)
        }
    }

    /// Handle points for resizing (image points). Rect-like: 8 handles (tl, tm, tr, mr, br, bm, bl, ml).
    static func handles(_ it: AnnoItem) -> [CGPoint] {
        if it.kind.isRectLike {
            let r = it.rect
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY),
                    CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
        }
        if it.kind == .line { return [it.p1, it.p2] }
        if it.kind == .arrow {
            var h = [it.p1, it.p2]
            if it.style == 3 { h.append(it.control ?? AnnoGeo.defaultControl(it.p1, it.p2)) }
            return h
        }
        return []
    }

    /// Resize a rect from handle `i` by (dx, dy).
    static func resize(_ r: CGRect, handle i: Int, dx: CGFloat, dy: CGFloat) -> CGRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        if [0, 6, 7].contains(i) { minX += dx }
        if [2, 3, 4].contains(i) { maxX += dx }
        if [0, 1, 2].contains(i) { minY += dy }
        if [4, 5, 6].contains(i) { maxY += dy }
        return CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
    }

    /// Full-resolution export (pixels = base image pixel density).
    static func render(doc: AnnoDoc, cache: AnnoEffectCache) -> CGImage? {
        let layout = AnnoLayout.compute(doc: doc)
        let s = doc.pixelScale
        let w = max(1, Int((layout.outerSize.width * s).rounded())), h = max(1, Int((layout.outerSize.height * s).rounded()))
        guard let ctx = ImageUtil.context(width: w, height: h) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: s, y: -s)
        ctx.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        drawDocument(doc: doc, layout: layout, items: doc.items, ctx: ctx, ds: s, cache: cache)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}


// MARK: - Settings-driven behaviour & wallpaper cache

enum AnnoSettings {
    static var shadowOnObjects: Bool { UserDefaults.standard.object(forKey: PrefKey.annoShadowOnObjects) as? Bool ?? true }
    static var autoExpandCanvas: Bool { UserDefaults.standard.bool(forKey: PrefKey.annoAutoExpandCanvas) }
    static var smoothDrawing: Bool { UserDefaults.standard.object(forKey: PrefKey.annoSmoothDrawing) as? Bool ?? true }
    static var inverseArrow: Bool { UserDefaults.standard.bool(forKey: PrefKey.annoInverseArrow) }
    static var rememberBackground: Bool { UserDefaults.standard.bool(forKey: PrefKey.annoRememberBackground) }
    static var alwaysOnTop: Bool { UserDefaults.standard.bool(forKey: PrefKey.annoAlwaysOnTop) }
    static var showDockIcon: Bool { UserDefaults.standard.object(forKey: PrefKey.annoShowDockIcon) as? Bool ?? true }
    static var showColorNames: Bool { UserDefaults.standard.bool(forKey: PrefKey.annoShowColorNames) }
    static var highlighterSmartSize: Bool { UserDefaults.standard.object(forKey: PrefKey.highlighterSmartSize) as? Bool ?? true }
    static let sidebarOpenKey = "lenscap.annotate.backgroundSidebarOpen"
}

enum AnnoWallpaperCache {
    nonisolated(unsafe) private static var store: [String: CGImage] = [:]
    static func image(_ index: Int, size: CGSize) -> CGImage? {
        // Render at a bucketed size so slider drags don't regenerate every frame.
        let w = max(64, (Int(size.width) / 256 + 1) * 256), h = max(64, (Int(size.height) / 256 + 1) * 256)
        let key = "\(index)-\(w)x\(h)"
        if let c = store[key] { return c }
        let img: CGImage? = Thread.isMainThread
            ? MainActor.assumeIsolated { Wallpapers.builtin(index, size: CGSize(width: w, height: h)) }
            : DispatchQueue.main.sync { MainActor.assumeIsolated { Wallpapers.builtin(index, size: CGSize(width: w, height: h)) } }
        if store.count > 24 { store.removeAll() }
        if let img { store[key] = img }
        return img
    }
}
