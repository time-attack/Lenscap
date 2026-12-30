import AppKit

/// Direction content moves while scrolling. Vertical = rows, horizontal = columns.
enum ScrollStitchAxis: Sendable { case vertical, horizontal }

/// Per-line fingerprint of a frame: every line (row for vertical, column for horizontal) is reduced to
/// `bins` grayscale averages taken across the line. Lines keep full resolution so offsets are pixel exact.
struct ScrollLineSignature {
    let lines: Int
    let bins: Int
    let data: [Float]   // lines * bins, line-major
}

/// Pure stitching logic. No UI, no global state, safe to call from any thread.
enum ScrollStitcher {
    static let bins = 48
    /// Mean per-bin grayscale difference under which two lines count as identical.
    static let equalTolerance: Float = 1.5
    /// Mean per-bin difference under which a line pair counts as an inlier when scoring an offset.
    static let inlierTolerance: Float = 3.0

    struct Match: Equatable {
        /// Lines the content moved forward (new content appears at the end). 0 = no movement.
        var offset: Int
        /// Leading lines identical in both frames (sticky header); excluded from matching.
        var lead: Int
        /// Trailing lines identical in both frames (sticky footer); excluded from matching.
        var trail: Int
        /// Fraction of informative lines that agreed at this offset (1 = perfect).
        var quality: Float
    }

    // MARK: Signatures

    static func grayPixels(_ image: CGImage) -> (buf: [UInt8], w: Int, h: Int)? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h)
        let ok: Bool = buf.withUnsafeMutableBytes { p in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (buf, w, h) : nil
    }

    static func signature(_ image: CGImage, axis: ScrollStitchAxis) -> ScrollLineSignature? {
        guard let (buf, w, h) = grayPixels(image) else { return nil }
        let lines = axis == .vertical ? h : w
        let cross = axis == .vertical ? w : h
        let B = min(bins, cross)
        var binOf = [Int](repeating: 0, count: cross)
        var counts = [Float](repeating: 0, count: B)
        for i in 0..<cross { let b = i * B / cross; binOf[i] = b; counts[b] += 1 }
        var data = [Float](repeating: 0, count: lines * B)
        buf.withUnsafeBufferPointer { p in
            binOf.withUnsafeBufferPointer { bo in
                data.withUnsafeMutableBufferPointer { d in
                    if axis == .vertical {
                        for y in 0..<h {
                            let row = y * w, base = y * B
                            for x in 0..<w { d[base + bo[x]] += Float(p[row + x]) }
                        }
                    } else {
                        for y in 0..<h {
                            let row = y * w, b = bo[y]
                            for x in 0..<w { d[x * B + b] += Float(p[row + x]) }
                        }
                    }
                    for l in 0..<lines { for b in 0..<B { d[l * B + b] /= counts[b] } }
                }
            }
        }
        return ScrollLineSignature(lines: lines, bins: B, data: data)
    }

    @inline(__always)
    private static func lineErr(_ a: UnsafeBufferPointer<Float>, _ i: Int, _ b: UnsafeBufferPointer<Float>, _ j: Int, _ B: Int) -> Float {
        var s: Float = 0
        let ai = i * B, bj = j * B
        for k in 0..<B { s += abs(a[ai + k] - b[bj + k]) }
        return s / Float(B)
    }

    // MARK: Matching

    /// Find how far `next` scrolled relative to `prev`. Returns nil when no confident match exists
    /// (scrolled too fast, scrolled backwards, or nothing distinctive in view).
    static func match(prev a: ScrollLineSignature, next b: ScrollLineSignature) -> Match? {
        guard a.lines == b.lines, a.bins == b.bins, a.lines >= 8 else { return nil }
        let n = a.lines, B = a.bins
        return a.data.withUnsafeBufferPointer { pa in
            b.data.withUnsafeBufferPointer { pb -> Match? in
                // Sticky bands: lines that are identical at the same position in both frames.
                var lead = 0
                while lead < n && lineErr(pa, lead, pb, lead, B) < equalTolerance { lead += 1 }
                if lead == n { return Match(offset: 0, lead: 0, trail: 0, quality: 1) }
                var trail = 0
                while trail < n && lineErr(pa, n - 1 - trail, pb, n - 1 - trail, B) < equalTolerance { trail += 1 }
                let maxBand = n * 2 / 5
                lead = min(lead, maxBand); trail = min(trail, maxBand)
                let end = n - trail
                let region = end - lead
                guard region >= 8 else { return nil }
                let minOverlap = max(6, region / 5)
                let maxD = region - minOverlap

                // Informative lines of `next`: edges and lines with contrast.
                var activity = [Float](repeating: 0, count: n)
                var informative: [Int] = []
                for y in lead..<end {
                    var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
                    for k in 0..<B { let v = pb[y * B + k]; lo = min(lo, v); hi = max(hi, v) }
                    let edge = y > lead ? lineErr(pb, y, pb, y - 1, B) : 0
                    activity[y] = edge * 2 + (hi - lo) * 0.25
                    if activity[y] >= 1.5 { informative.append(y) }
                }
                guard informative.count >= 3 else { return nil }

                // Stage 1: score every offset on ~96 spread-out, high-activity sample lines.
                let bucketCount = min(96, informative.count)
                var samples: [Int] = []
                samples.reserveCapacity(bucketCount)
                var bucketBest = [Int](repeating: -1, count: bucketCount)
                for y in informative {
                    let bk = min(bucketCount - 1, (y - lead) * bucketCount / region)
                    if bucketBest[bk] < 0 || activity[y] > activity[bucketBest[bk]] { bucketBest[bk] = y }
                }
                for y in bucketBest where y >= 0 { samples.append(y) }
                samples.sort()
                let cap: Float = 40
                var scored: [(d: Int, score: Float)] = []
                scored.reserveCapacity(maxD + 1)
                for d in 0...max(0, maxD) {
                    let limit = end - d
                    var sum: Float = 0, cnt = 0
                    for y in samples {
                        if y >= limit { break }
                        sum += min(cap, lineErr(pb, y, pa, y + d, B)); cnt += 1
                    }
                    if cnt < 3 { continue }
                    scored.append((d, sum / Float(cnt)))
                }
                guard !scored.isEmpty else { return nil }
                scored.sort { $0.score < $1.score || ($0.score == $1.score && $0.d < $1.d) }

                // Stage 2: verify the best candidates against all informative lines.
                var best: (d: Int, frac: Float, mean: Float, count: Int)?
                for cand in scored.prefix(16) {
                    let d = cand.d, limit = end - d
                    var inl = 0, cnt = 0
                    var sum: Float = 0
                    for y in informative {
                        if y >= limit { break }
                        let e = lineErr(pb, y, pa, y + d, B)
                        if e < inlierTolerance { inl += 1 }
                        sum += min(cap, e); cnt += 1
                    }
                    guard cnt >= 3 else { continue }
                    var frac = Float(inl) / Float(cnt)
                    if cnt < 12 { frac -= 0.2 }          // few lines left to compare: less trustworthy
                    let mean = sum / Float(cnt)
                    if let b0 = best {
                        let better = frac > b0.frac + 0.02
                            || (abs(frac - b0.frac) <= 0.02 && (mean < b0.mean - 0.25 || (abs(mean - b0.mean) <= 0.25 && d < b0.d)))
                        if better { best = (d, frac, mean, cnt) }
                    } else { best = (d, frac, mean, cnt) }
                }
                guard let win = best, win.frac >= 0.75 else { return nil }
                return Match(offset: win.d, lead: lead, trail: trail, quality: win.frac)
            }
        }
    }

    /// Convenience: scroll offset between two equally-sized frames, or nil if they can't be matched.
    static func offset(prev: CGImage, next: CGImage, axis: ScrollStitchAxis) -> Int? {
        guard let a = signature(prev, axis: axis), let b = signature(next, axis: axis) else { return nil }
        return match(prev: a, next: b)?.offset
    }

    // MARK: Image helpers

    static func lineCount(_ img: CGImage, _ axis: ScrollStitchAxis) -> Int { axis == .vertical ? img.height : img.width }

    /// Copy `[from, to)` lines of `img` into a fresh, self-owned bitmap (crops alone would retain the whole frame).
    static func copyLines(_ img: CGImage, from: Int, to: Int, axis: ScrollStitchAxis) -> CGImage? {
        guard to > from else { return nil }
        let r = axis == .vertical ? CGRect(x: 0, y: from, width: img.width, height: to - from)
                                  : CGRect(x: from, y: 0, width: to - from, height: img.height)
        guard let crop = img.cropping(to: r),
              let ctx = ImageUtil.context(width: crop.width, height: crop.height) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return ctx.makeImage()
    }

    /// Concatenate images along `axis` (first image at top / left).
    static func concatenate(_ parts: [CGImage], axis: ScrollStitchAxis) -> CGImage? {
        guard let first = parts.first else { return nil }
        let total = parts.reduce(0) { $0 + lineCount($1, axis) }
        let w = axis == .vertical ? first.width : total
        let h = axis == .vertical ? total : first.height
        guard let ctx = ImageUtil.context(width: w, height: h) else { return nil }
        ctx.interpolationQuality = .high
        var pos = 0
        for p in parts {
            if axis == .vertical {
                ctx.draw(p, in: CGRect(x: 0, y: h - pos - p.height, width: w, height: p.height))
                pos += p.height
            } else {
                ctx.draw(p, in: CGRect(x: pos, y: 0, width: p.width, height: h))
                pos += p.width
            }
        }
        return ctx.makeImage()
    }

    /// Apply a match: drop the last `match.trail` lines already stitched (they were the old footer) and append
    /// `next[n - trail - offset, n)` = newly revealed content followed by the current footer.
    static func append(strips: inout [CGImage], next: CGImage, match: Match, axis: ScrollStitchAxis) {
        guard match.offset > 0 else { return }
        let n = lineCount(next, axis)
        var drop = min(match.trail, max(0, strips.reduce(0) { $0 + lineCount($1, axis) } - 1))
        while drop > 0, let last = strips.last {
            let len = lineCount(last, axis)
            if len <= drop { strips.removeLast(); drop -= len }
            else { if let c = copyLines(last, from: 0, to: len - drop, axis: axis) { strips[strips.count - 1] = c }; drop = 0 }
        }
        let from = max(0, n - match.trail - match.offset)
        if let s = copyLines(next, from: from, to: n, axis: axis) { strips.append(s) }
    }

    // MARK: Self test

    private struct TestRNG {
        var s: UInt64
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
        mutating func int(_ r: ClosedRange<Int>) -> Int { r.lowerBound + Int(next() % UInt64(r.upperBound - r.lowerBound + 1)) }
        mutating func unit() -> CGFloat { CGFloat(next() % 10_000) / 10_000 }
    }

    /// Varied synthetic "page": text-like glyph rows, blocks of colour and a blank gap.
    private static func synthPage(width: Int, height: Int, seed: UInt64) -> CGImage? {
        guard let ctx = ImageUtil.context(width: width, height: height) else { return nil }
        var rng = TestRNG(s: seed)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let long = max(width, height), short = min(width, height)
        let vertical = height >= width
        func rect(_ along: Int, _ across: Int, _ alen: Int, _ clen: Int) -> CGRect {
            // along = position on the long axis measured from the start (top / left)
            vertical ? CGRect(x: across, y: height - along - alen, width: clen, height: alen)
                     : CGRect(x: along, y: across, width: alen, height: clen)
        }
        var pos = 4
        while pos < long - 20 {
            if pos > long / 3 && pos < long / 3 + 110 { pos += 110; continue }   // blank gap
            if rng.int(0...5) == 0 {
                let len = rng.int(20...70)
                ctx.setFillColor(CGColor(srgbRed: rng.unit(), green: rng.unit(), blue: rng.unit(), alpha: 1))
                ctx.fill(rect(pos, rng.int(0...short / 3), len, rng.int(short / 3...short - short / 3)))
                pos += len + rng.int(4...12)
            } else {
                let lineH = rng.int(9...14)
                var across = rng.int(2...14)
                while across < short - 12 {
                    let gw = rng.int(3...9)
                    ctx.setFillColor(CGColor(srgbRed: rng.unit() * 0.4, green: rng.unit() * 0.4, blue: rng.unit() * 0.4, alpha: 1))
                    let gh = rng.int(lineH / 2...lineH)
                    ctx.fill(rect(pos + lineH - gh, across, gh, gw))
                    across += gw + rng.int(1...4) + (rng.int(0...6) == 0 ? 8 : 0)
                }
                pos += lineH + rng.int(3...9)
            }
        }
        return ctx.makeImage()
    }

    private static func rgba(_ img: CGImage) -> [UInt8]? {
        guard let ctx = ImageUtil.context(width: img.width, height: img.height) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard let d = ctx.data else { return nil }
        let count = ctx.bytesPerRow * img.height
        return Array(UnsafeBufferPointer(start: d.assumingMemoryBound(to: UInt8.self), count: count))
    }

    private static func same(_ a: CGImage?, _ b: CGImage?) -> Bool {
        guard let a, let b, a.width == b.width, a.height == b.height, let pa = rgba(a), let pb = rgba(b) else { return false }
        return pa == pb
    }

    /// Run a frame sequence through a session and compare with the expected result.
    private static func runCase(frames: [CGImage], expected: CGImage?, axis: ScrollStitchAxis?, name: String, log: Bool) -> Bool {
        let session = ScrollStitchSession(thumbCross: 60)
        if let axis { session.lockAxis(axis) }
        for f in frames { _ = session.feed(f) }
        let out = session.compose()
        let ok = same(out, expected)
        if log { print("[ScrollStitcher.selfTest] \(name): \(ok ? "ok" : "FAILED") out=\(out.map { "\($0.width)x\($0.height)" } ?? "nil") expected=\(expected.map { "\($0.width)x\($0.height)" } ?? "nil")") }
        return ok
    }

    /// Synthesises pages, slices overlapping frames (incl. repeated frames, sticky header/footer and horizontal
    /// scrolling), stitches them and checks the output is pixel-identical to the source.
    static func selfTest(log: Bool = true) -> Bool {
        var all = true
        let n = 480
        let steps = [0, 37, 37, 150, 361, 362, 500, 711, 712, 900, 1131, 1300, 1490, 1650, 1902, 2050]

        // 1. Plain vertical scroll.
        if let page = synthPage(width: 320, height: 2400, seed: 0x9E3779B97F4A7C15) {
            let pos = steps.map { min($0, page.height - n) }
            let frames = pos.compactMap { page.cropping(to: CGRect(x: 0, y: $0, width: page.width, height: n)) }
            let expected = page.cropping(to: CGRect(x: 0, y: 0, width: page.width, height: pos.last! + n))
            all = runCase(frames: frames, expected: expected, axis: nil, name: "vertical", log: log) && all
            // Pure offset API.
            let d = offset(prev: frames[1], next: frames[3], axis: .vertical)
            if d != 113 { all = false; if log { print("[ScrollStitcher.selfTest] offset(): FAILED got \(String(describing: d))") } }
            if offset(prev: frames[1], next: frames[2], axis: .vertical) != 0 { all = false; if log { print("[ScrollStitcher.selfTest] identical: FAILED") } }
        } else { all = false }

        // 2. Horizontal scroll (axis auto-detected).
        if let page = synthPage(width: 2400, height: 300, seed: 0xD1B54A32D192ED03) {
            let pos = steps.map { min($0, page.width - n) }
            let frames = pos.compactMap { page.cropping(to: CGRect(x: $0, y: 0, width: n, height: page.height)) }
            let expected = page.cropping(to: CGRect(x: 0, y: 0, width: pos.last! + n, height: page.height))
            all = runCase(frames: frames, expected: expected, axis: nil, name: "horizontal", log: log) && all
        } else { all = false }

        // 3. Sticky header (44 px) and footer (36 px) that never move.
        if let page = synthPage(width: 320, height: 2400, seed: 0x94D049BB133111EB),
           let header = synthPage(width: 320, height: 44, seed: 0x1234567),
           let footer = synthPage(width: 320, height: 36, seed: 0x7654321) {
            let hh = 44, fh = 36, mid = n - hh - fh
            let pos = steps.map { min($0, page.height - n) }
            var frames: [CGImage] = []
            for p in pos {
                guard let body = page.cropping(to: CGRect(x: 0, y: p + hh, width: page.width, height: mid)),
                      let f = concatenate([header, body, footer], axis: .vertical) else { continue }
                frames.append(f)
            }
            let content = page.cropping(to: CGRect(x: 0, y: hh, width: page.width, height: pos.last! + mid))!
            let expected = concatenate([header, content, footer], axis: .vertical)
            all = runCase(frames: frames, expected: expected, axis: .vertical, name: "sticky header+footer", log: log) && all
        } else { all = false }

        if log { print("[ScrollStitcher.selfTest] \(all ? "PASSED" : "FAILED")") }
        return all
    }
}

/// Stateful stitching session (not thread-safe; feed it from one task at a time).
final class ScrollStitchSession: @unchecked Sendable {
    enum FeedResult: Equatable { case first, unchanged, appended(Int), noMatch, sizeMismatch }

    private(set) var axis: ScrollStitchAxis?
    private var strips: [CGImage] = []
    private var thumbs: [CGImage?] = []
    private var prev: CGImage?
    private var prevSigV: ScrollLineSignature?
    private var prevSigH: ScrollLineSignature?
    /// Preview thumbnail size across the axis, in pixels.
    let thumbCross: CGFloat
    private(set) var frameCount = 0

    init(thumbCross: CGFloat = 300) { self.thumbCross = thumbCross }

    func lockAxis(_ a: ScrollStitchAxis) { axis = a }

    /// Stitched length along the axis, in pixels.
    var length: Int { strips.reduce(0) { $0 + ScrollStitcher.lineCount($1, axis ?? .vertical) } }
    var isEmpty: Bool { strips.isEmpty }

    func feed(_ frame: CGImage) -> FeedResult {
        guard let p = prev else {
            prev = frame
            if let a = axis { if a == .vertical { prevSigV = ScrollStitcher.signature(frame, axis: .vertical) } else { prevSigH = ScrollStitcher.signature(frame, axis: .horizontal) } }
            else { prevSigV = ScrollStitcher.signature(frame, axis: .vertical); prevSigH = ScrollStitcher.signature(frame, axis: .horizontal) }
            if let c = ScrollStitcher.copyLines(frame, from: 0, to: frame.height, axis: .vertical) { setStrips([c]) }
            frameCount = 1
            return .first
        }
        guard frame.width == p.width, frame.height == p.height else { return .sizeMismatch }
        frameCount += 1

        var chosen: (ScrollStitchAxis, ScrollStitcher.Match, ScrollLineSignature)?
        if let a = axis {
            guard let sig = ScrollStitcher.signature(frame, axis: a),
                  let prevSig = a == .vertical ? prevSigV : prevSigH else { return .noMatch }
            guard let m = ScrollStitcher.match(prev: prevSig, next: sig) else { return .noMatch }
            chosen = (a, m, sig)
        } else {
            let sv = ScrollStitcher.signature(frame, axis: .vertical)
            let sh = ScrollStitcher.signature(frame, axis: .horizontal)
            let mv = (prevSigV != nil && sv != nil) ? ScrollStitcher.match(prev: prevSigV!, next: sv!) : nil
            let mh = (prevSigH != nil && sh != nil) ? ScrollStitcher.match(prev: prevSigH!, next: sh!) : nil
            let v = (mv?.offset ?? 0) > 0, h = (mh?.offset ?? 0) > 0
            if v && (!h || mv!.quality >= mh!.quality) { chosen = (.vertical, mv!, sv!) }
            else if h { chosen = (.horizontal, mh!, sh!) }
            else if mv != nil || mh != nil { return .unchanged }
            else { return .noMatch }
        }
        guard let (a, m, sig) = chosen else { return .noMatch }
        if m.offset == 0 { return .unchanged }
        if axis == nil { axis = a; thumbs = strips.map { makeThumb($0) } }
        var s = strips
        ScrollStitcher.append(strips: &s, next: frame, match: m, axis: a)
        setStrips(s)
        prev = frame
        if a == .vertical { prevSigV = sig; prevSigH = nil } else { prevSigH = sig; prevSigV = nil }
        return .appended(m.offset)
    }

    func compose() -> CGImage? { ScrollStitcher.concatenate(strips, axis: axis ?? .vertical) }

    /// Small preview of everything stitched so far.
    func preview() -> CGImage? {
        let ts = thumbs.compactMap { $0 }
        guard ts.count == thumbs.count else { return nil }
        return ScrollStitcher.concatenate(ts, axis: axis ?? .vertical)
    }

    /// Replace strips, reusing thumbnails for strips that did not change.
    private func setStrips(_ s: [CGImage]) {
        var newThumbs: [CGImage?] = []
        for (i, img) in s.enumerated() {
            if i < strips.count, strips[i] === img { newThumbs.append(thumbs[i]) } else { newThumbs.append(makeThumb(img)) }
        }
        strips = s
        thumbs = newThumbs
    }

    private func makeThumb(_ img: CGImage) -> CGImage? {
        let a = axis ?? .vertical
        let cross = CGFloat(a == .vertical ? img.width : img.height)
        let k = min(1, thumbCross / max(1, cross))
        let w = max(1, Int((CGFloat(img.width) * k).rounded())), h = max(1, Int((CGFloat(img.height) * k).rounded()))
        return ImageUtil.resize(img, width: w, height: h)
    }
}
