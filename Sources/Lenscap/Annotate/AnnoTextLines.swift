import AppKit
import Vision

/// Smart highlighter: snaps a mostly-horizontal highlighter stroke onto the text line beneath it,
/// using on-device text detection of the base image (cached per image).
@MainActor
enum AnnoTextLines {
    private static var cache: [UUID: [CGRect]] = [:]

    /// Text line rectangles in image points (top-left origin).
    static func lines(_ doc: AnnoDoc) -> [CGRect] {
        if let c = cache[doc.baseID] { return c }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .fast
        req.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: doc.base, options: [:])
        try? handler.perform([req])
        let W = doc.baseSize.width, H = doc.baseSize.height
        let rects: [CGRect] = (req.results ?? []).map { o in
            let b = o.boundingBox
            return CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H)
        }
        if cache.count > 8 { cache.removeAll() }
        cache[doc.baseID] = rects
        return rects
    }

    static func snapHighlighter(_ it: inout AnnoItem, doc: AnnoDoc) {
        guard let first = it.points.first, let last = it.points.last else { return }
        let ys = it.points.map(\.y)
        let span = (ys.max() ?? 0) - (ys.min() ?? 0)
        let dx = abs(last.x - first.x)
        // Only straight-ish horizontal strokes are snapped.
        guard dx > 12, span < max(14, dx * 0.25) else { return }
        let midY = ys.reduce(0, +) / CGFloat(ys.count)
        let minX = min(first.x, last.x), maxX = max(first.x, last.x)
        let hits = lines(doc).filter { r in
            r.minY - 4 <= midY && midY <= r.maxY + 4 && r.maxX > minX && r.minX < maxX
        }
        guard let line = hits.min(by: { abs($0.midY - midY) < abs($1.midY - midY) }) else { return }
        let h = line.height * 1.08
        it.width = max(6, min(80, h))
        let y = line.midY
        it.points = [CGPoint(x: minX, y: y), CGPoint(x: maxX, y: y)]
    }
}
