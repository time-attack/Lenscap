import AppKit
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - Cursor sprites (original, code-drawn)

enum VECursorArt {
    /// Height of the sprite bitmaps in pixels.
    static let spriteHeight: CGFloat = 128
    /// Arrow outline in a unit box (top-left origin).
    private static let arrow: [CGPoint] = [
        CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 0.80), CGPoint(x: 0.19, y: 0.62), CGPoint(x: 0.31, y: 0.92),
        CGPoint(x: 0.45, y: 0.86), CGPoint(x: 0.33, y: 0.57), CGPoint(x: 0.58, y: 0.57),
    ]
    /// Sprite plus hotspot offset (pixels from the sprite's top-left).
    static func sprite(_ style: VECursorStyle) -> (CGImage, CGPoint) {
        let h = spriteHeight, w = style == .dot ? h * 0.5 : h * 0.72
        let pad: CGFloat = 10
        let W = Int(w + pad * 2), H = Int((style == .dot ? h * 0.5 : h) + pad * 2)
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // flip to top-left origin
        ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 6, color: CGColor(gray: 0, alpha: 0.35))
        if style == .dot {
            let d = h * 0.5 - 4
            let r = CGRect(x: pad + 2, y: pad + 2, width: d, height: d)
            ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 0.82)); ctx.fillEllipse(in: r)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 1)); ctx.setLineWidth(5); ctx.strokeEllipse(in: r.insetBy(dx: 2.5, dy: 2.5))
            return (ctx.makeImage()!, CGPoint(x: pad + 2 + d / 2, y: pad + 2 + d / 2))
        }
        let path = CGMutablePath()
        path.addLines(between: arrow.map { CGPoint(x: pad + 4 + $0.x * h, y: pad + 4 + $0.y * (h - 8)) })
        path.closeSubpath()
        let fill = style == .classic ? CGColor(gray: 0.05, alpha: 1) : CGColor(gray: 1, alpha: 1)
        let stroke = style == .classic ? CGColor(gray: 1, alpha: 1) : CGColor(gray: 0.05, alpha: 1)
        ctx.addPath(path); ctx.setFillColor(fill); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path); ctx.setStrokeColor(stroke); ctx.setLineWidth(style == .classic ? 7 : 6); ctx.setLineJoin(.round); ctx.strokePath()
        return (ctx.makeImage()!, CGPoint(x: pad + 4, y: pad + 4))
    }

    static func ring() -> CGImage {
        let s = 256
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let r = CGRect(x: 0, y: 0, width: s, height: s).insetBy(dx: 14, dy: 14)
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 1, alpha: 0.18)); ctx.fillEllipse(in: r)
        ctx.setStrokeColor(CGColor(srgbRed: 0.25, green: 0.55, blue: 1, alpha: 0.95)); ctx.setLineWidth(16); ctx.strokeEllipse(in: r)
        return ctx.makeImage()!
    }
}

// MARK: - Cursor path sampling (springs)

struct VECursorPath: Sendable {
    let rate: Double = 120
    let raw: [CGPoint]        // source pixels, top-left origin
    let smooth: [CGPoint]
    let camera: [CGPoint]
    let presses: [(Double, Double)]   // (down, up) seconds
    let clicks: [(Double, CGPoint)]

    init(track: CursorTrack, source: CGSize, duration: Double) {
        let sx = source.width / max(1, track.videoWidth), sy = source.height / max(1, track.videoHeight)
        let ev = track.events.filter { $0.kind != .key }.sorted { $0.t < $1.t }
        let n = max(2, Int(duration * rate) + 2)
        var raw = [CGPoint](repeating: CGPoint(x: source.width / 2, y: source.height / 2), count: n)
        if !ev.isEmpty {
            var j = 0
            for i in 0..<n {
                let t = Double(i) / rate
                while j + 1 < ev.count && ev[j + 1].t <= t { j += 1 }
                let a = ev[j]
                var p = CGPoint(x: a.x * sx, y: a.y * sy)
                if t > a.t, j + 1 < ev.count {
                    let b = ev[j + 1]
                    let f = (t - a.t) / max(0.0001, b.t - a.t)
                    p = CGPoint(x: (a.x + (b.x - a.x) * f) * sx, y: (a.y + (b.y - a.y) * f) * sy)
                } else if t < a.t { p = CGPoint(x: ev[0].x * sx, y: ev[0].y * sy) }
                raw[i] = p
            }
        }
        self.raw = raw
        self.smooth = VECursorPath.spring(raw, omega: 14, rate: rate)
        self.camera = VECursorPath.spring(raw, omega: 2.6, rate: rate)
        var presses: [(Double, Double)] = []
        var clicks: [(Double, CGPoint)] = []
        var down: Double?
        for e in ev {
            if e.kind == .down || e.kind == .rightDown {
                down = e.t; clicks.append((e.t, CGPoint(x: e.x * sx, y: e.y * sy)))
            } else if (e.kind == .up || e.kind == .rightUp), let d = down {
                presses.append((d, max(e.t, d + 0.06))); down = nil
            }
        }
        if let d = down { presses.append((d, d + 0.15)) }
        self.presses = presses
        self.clicks = clicks
    }

    /// Critically damped spring follow (semi-implicit Euler).
    static func spring(_ target: [CGPoint], omega: Double, rate: Double) -> [CGPoint] {
        guard let first = target.first else { return [] }
        var out = [CGPoint](); out.reserveCapacity(target.count)
        var x = first, v = CGPoint.zero
        let dt = 1 / rate, w = omega
        for t in target {
            let ax = -2 * w * v.x - w * w * (x.x - t.x)
            let ay = -2 * w * v.y - w * w * (x.y - t.y)
            v.x += ax * dt; v.y += ay * dt
            x.x += v.x * dt; x.y += v.y * dt
            out.append(x)
        }
        return out
    }

    func sample(_ arr: [CGPoint], _ t: Double) -> CGPoint {
        guard !arr.isEmpty else { return .zero }
        let f = max(0, t * rate)
        let i = min(arr.count - 1, Int(f)), j = min(arr.count - 1, i + 1)
        let k = f - Double(i)
        return CGPoint(x: arr[i].x + (arr[j].x - arr[i].x) * k, y: arr[i].y + (arr[j].y - arr[i].y) * k)
    }

    func pressAmount(_ t: Double) -> Double {
        var m = 0.0
        for (d, u) in presses where d <= t + 0.001 {
            let a = t <= u ? min(1, (t - d) / 0.07) : max(0, 1 - (t - u) / 0.12)
            m = max(m, a)
        }
        return m
    }
}

// MARK: - Renderer (thread-safe, immutable)

final class VERenderer: @unchecked Sendable {
    let state: VEEditState
    let source: CGSize
    let output: CGSize
    let timeOffset: Double
    let pixelsPerPoint: CGFloat
    let drawCursor: Bool
    private let path: VECursorPath?
    private let background: CIImage
    private let contentRect: CGRect
    private let mask: CIImage?
    private let shadowImage: CIImage?
    private let cursorSprite: CIImage
    private let cursorHotspot: CGPoint
    private let ring: CIImage

    init(state: VEEditState, source: CGSize, output: CGSize, timeOffset: Double, duration: Double,
         track: CursorTrack?, backgroundImage: CGImage?) {
        self.state = state
        self.source = source
        self.output = output
        self.timeOffset = timeOffset
        if let track {
            path = VECursorPath(track: track, source: source, duration: duration)
            pixelsPerPoint = CGFloat(track.pixelsPerPoint) * source.width / max(1, CGFloat(track.videoWidth))
            drawCursor = track.cursorHidden && state.showCursor
        } else {
            path = nil; pixelsPerPoint = 2; drawCursor = false
        }
        let full = CGRect(origin: .zero, size: output)
        // Background
        var bg: CIImage = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: full)
        switch state.bgKind {
        case .none: break
        case .color:
            bg = CIImage(color: CIColor(color: NSColor(hex: state.bgColor)) ?? CIColor(red: 0, green: 0, blue: 0)).cropped(to: full)
        case .gradient:
            let g = VEGradient.all[max(0, min(VEGradient.all.count - 1, state.bgGradient))]
            if let img = g.image(size: output) { bg = CIImage(cgImage: img) }
        case .wallpaper, .image:
            if let img = backgroundImage {
                let ci = CIImage(cgImage: img)
                let k = max(output.width / ci.extent.width, output.height / ci.extent.height)
                let s = ci.transformed(by: CGAffineTransform(scaleX: k, y: k))
                bg = s.transformed(by: CGAffineTransform(translationX: (output.width - s.extent.width) / 2 - s.extent.minX,
                                                         y: (output.height - s.extent.height) / 2 - s.extent.minY)).cropped(to: full)
            }
        }
        background = bg
        let cr = VEGeometry.contentRect(canvas: output, source: source, state: state)
        contentRect = cr
        let short = min(output.width, output.height)
        if state.hasBackground && state.cornerRadius > 0.0005 {
            let f = CIFilter.roundedRectangleGenerator()
            f.extent = cr
            f.radius = Float(min(cr.width, cr.height) / 2 * 0.999 > CGFloat(state.cornerRadius) * short ? CGFloat(state.cornerRadius) * short : min(cr.width, cr.height) / 2)
            f.color = CIColor(red: 1, green: 1, blue: 1)
            mask = f.outputImage
        } else { mask = nil }
        if state.hasBackground && state.shadow > 0.01 {
            let base = mask ?? CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: cr)
            let dark = base.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(0.5 * state.shadow)),
            ])
            let radius = short * 0.016 * CGFloat(0.4 + state.shadow)
            shadowImage = dark.clampedToExtent().cropped(to: cr.insetBy(dx: -radius * 3, dy: -radius * 3))
                .applyingGaussianBlur(sigma: Double(radius))
                .transformed(by: CGAffineTransform(translationX: 0, y: -short * 0.012 * CGFloat(0.5 + state.shadow)))
                .cropped(to: full)
        } else { shadowImage = nil }
        let (sp, hot) = VECursorArt.sprite(state.cursorStyle)
        cursorSprite = CIImage(cgImage: sp)
        cursorHotspot = hot
        ring = CIImage(cgImage: VECursorArt.ring())
    }

    // MARK: zoom

    struct ZoomParams { var scale: CGFloat; var center: CGPoint } // center in source px, top-left origin

    func zoom(at t: Double) -> ZoomParams {
        var best: (VEZoom, Double)?
        for z in state.zooms {
            let p = VEZoomMath.progress(z, t: t, ramp: state.zoomAnimation)
            if p > 0, p > (best?.1 ?? 0) { best = (z, p) }
        }
        let mid = CGPoint(x: source.width / 2, y: source.height / 2)
        guard let (z, p) = best else { return ZoomParams(scale: 1, center: mid) }
        let s = CGFloat(1 + (z.level - 1) * p)
        var c: CGPoint
        if z.mode == .manual || path == nil {
            c = z.mode == .manual ? CGPoint(x: z.focusX * source.width, y: z.focusY * source.height) : mid
        } else {
            c = path!.sample(path!.camera, t)
        }
        let vw = source.width / s, vh = source.height / s
        c.x = min(max(c.x, vw / 2), source.width - vw / 2)
        c.y = min(max(c.y, vh / 2), source.height - vh / 2)
        return ZoomParams(scale: s, center: c)
    }

    /// Map a source point (top-left px) to output CI coords at time t (for UI overlays/hit tests).
    func outputPoint(fromSource p: CGPoint, at t: Double) -> CGPoint {
        let z = zoom(at: t)
        let ci = CGPoint(x: p.x, y: source.height - p.y)
        let o = CGPoint(x: z.center.x - source.width / z.scale / 2, y: (source.height - z.center.y) - source.height / z.scale / 2)
        let zx = (ci.x - o.x) * z.scale, zy = (ci.y - o.y) * z.scale
        let k = contentRect.width / source.width
        return CGPoint(x: contentRect.minX + zx * k, y: contentRect.minY + zy * k)
    }

    /// Inverse of the unzoomed placement: output CI point → normalized source (top-left).
    func normalizedSource(fromOutput p: CGPoint) -> CGPoint {
        let x = (p.x - contentRect.minX) / contentRect.width
        let y = 1 - (p.y - contentRect.minY) / contentRect.height
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    // MARK: frame

    func render(_ frame: CIImage, compositionTime: Double) -> CIImage {
        let t = compositionTime + timeOffset
        let srcRect = CGRect(origin: .zero, size: source)
        var img = frame.transformed(by: CGAffineTransform(translationX: -frame.extent.minX, y: -frame.extent.minY))
        if abs(img.extent.width - source.width) > 0.5 || abs(img.extent.height - source.height) > 0.5 {
            img = img.transformed(by: CGAffineTransform(scaleX: source.width / img.extent.width, y: source.height / img.extent.height))
        }

        // Cursor + click effects drawn in source space so they zoom with the content.
        if drawCursor, let path {
            for (ct, p) in path.clicks where state.rippleAnimation && t >= ct && t < ct + 0.6 {
                let q = (t - ct) / 0.6
                let eased = 1 - pow(1 - q, 3)
                let radius = (5 + 17 * eased) * pixelsPerPoint * CGFloat(min(1.6, max(0.7, state.cursorSize)))
                let k = radius * 2 / ring.extent.width
                let r = ring.transformed(by: CGAffineTransform(scaleX: k, y: k))
                    .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(1 - q))])
                let ciP = CGPoint(x: p.x, y: source.height - p.y)
                img = r.transformed(by: CGAffineTransform(translationX: ciP.x - radius, y: ciP.y - radius)).composited(over: img)
            }
            let p = path.sample(state.smoothCursor ? path.smooth : path.raw, t)
            let press = state.pressEffect ? path.pressAmount(t) : 0
            let targetH = 22 * pixelsPerPoint * CGFloat(state.cursorSize) * CGFloat(1 - 0.18 * press)
            let k = targetH / VECursorArt.spriteHeight
            let sp = cursorSprite.transformed(by: CGAffineTransform(scaleX: k, y: k))
            let hot = CGPoint(x: cursorHotspot.x * k, y: cursorHotspot.y * k)
            let ciP = CGPoint(x: p.x, y: source.height - p.y)
            img = sp.transformed(by: CGAffineTransform(translationX: ciP.x - hot.x, y: ciP.y - (sp.extent.height - hot.y)))
                .composited(over: img)
        }
        img = img.cropped(to: srcRect)

        // Zoom
        let z = zoom(at: t)
        if z.scale > 1.0005 {
            let o = CGPoint(x: z.center.x - source.width / z.scale / 2, y: (source.height - z.center.y) - source.height / z.scale / 2)
            img = img.clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: z.scale, y: z.scale).translatedBy(x: -o.x, y: -o.y))
                .cropped(to: srcRect)
        }

        // Motion blur proportional to zoom/pan velocity.
        if state.motionBlur, !state.zooms.isEmpty {
            let dt = 1.0 / 30
            let z0 = zoom(at: t - dt)
            let ds = abs(z.scale - z0.scale) / z.scale / CGFloat(dt)
            let pan = hypot(z.center.x - z0.center.x, z.center.y - z0.center.y) * z.scale / CGFloat(dt)
            let intensity = CGFloat(state.motionBlurIntensity)
            if ds > 0.08 {
                let amount = min(source.width * 0.008, ds * source.width * 0.004 * intensity)
                if amount > 0.5 {
                    img = img.clampedToExtent().applyingFilter("CIZoomBlur", parameters: [
                        "inputCenter": CIVector(x: source.width / 2, y: source.height / 2), "inputAmount": amount,
                    ]).cropped(to: srcRect)
                }
            }
            let panPts = pan / max(1, source.width) * 1000
            if panPts > 240 {
                let radius = min(source.width * 0.006, panPts / 240 * 1.0 * intensity * source.width / 1000)
                if radius > 0.5 {
                    let ang = atan2(-(z.center.y - z0.center.y), z.center.x - z0.center.x)
                    img = img.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [
                        kCIInputRadiusKey: radius, kCIInputAngleKey: ang,
                    ]).cropped(to: srcRect)
                }
            }
        }

        // Place on canvas
        let k = contentRect.width / source.width
        var placed = img.transformed(by: CGAffineTransform(scaleX: k, y: contentRect.height / source.height)
            .concatenating(CGAffineTransform(translationX: contentRect.minX, y: contentRect.minY)))
        if let mask {
            placed = placed.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: mask,
            ])
        }
        var base = background
        if let shadowImage { base = shadowImage.composited(over: base) }
        return placed.composited(over: base).cropped(to: CGRect(origin: .zero, size: output))
    }
}

// MARK: - AVFoundation compositor

final class VEInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    let renderer: VERenderer

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, renderer: VERenderer) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.renderer = renderer
        self.requiredSourceTrackIDs = [NSNumber(value: trackID)]
    }
}

final class VECompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                     .cacheIntermediates: false])
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
    ]
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let ins = request.videoCompositionInstruction as? VEInstruction,
              let src = request.sourceFrame(byTrackID: ins.trackID),
              let out = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: "Lenscap.VE", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing frame"]))
            return
        }
        let img = ins.renderer.render(CIImage(cvPixelBuffer: src), compositionTime: request.compositionTime.seconds)
        let size = CGSize(width: CVPixelBufferGetWidth(out), height: CVPixelBufferGetHeight(out))
        var final = img
        if abs(size.width - ins.renderer.output.width) > 0.5 {
            final = img.transformed(by: CGAffineTransform(scaleX: size.width / ins.renderer.output.width, y: size.height / ins.renderer.output.height))
        }
        VECompositor.context.render(final, to: out, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        request.finish(withComposedVideoFrame: out)
    }

    func cancelAllPendingVideoCompositionRequests() {}
}

// MARK: - Composition building & export

struct VEBuilt {
    let asset: AVAsset
    let videoComposition: AVVideoComposition
    let audioMix: AVAudioMix?
    let renderer: VERenderer
}

enum VEPipeline {
    /// Build a composition. `trimmed` = export (cut to trim range, audio honoring mute); preview keeps the full range.
    static func build(info: VESourceInfo, state: VEEditState, output: CGSize, trimmed: Bool,
                      backgroundImage: CGImage?) async throws -> VEBuilt {
        let comp = AVMutableComposition()
        let (ts, te) = state.trimRange(duration: info.duration)
        let range = trimmed ? CMTimeRange(start: CMTime(seconds: ts, preferredTimescale: 600), end: CMTime(seconds: te, preferredTimescale: 600))
                            : CMTimeRange(start: .zero, duration: CMTime(seconds: info.duration, preferredTimescale: 600))
        guard let srcV = try await info.asset.loadTracks(withMediaType: .video).first,
              let v = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NSError(domain: "Lenscap.VE", code: 2, userInfo: [NSLocalizedDescriptionKey: "No video"])
        }
        let srcRange = try await srcV.load(.timeRange)
        let r = range.intersection(srcRange)
        try v.insertTimeRange(r, of: srcV, at: .zero)
        var mix: AVMutableAudioMix?
        if !(trimmed && state.muted) {
            var params: [AVMutableAudioMixInputParameters] = []
            for a in try await info.asset.loadTracks(withMediaType: .audio) {
                guard let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                let ar = try await a.load(.timeRange)
                try? ca.insertTimeRange(r.intersection(ar), of: a, at: CMTimeSubtract(r.intersection(ar).start, r.start))
                let p = AVMutableAudioMixInputParameters(track: ca)
                p.setVolume(Float(state.volume), at: .zero)
                params.append(p)
            }
            if !params.isEmpty { mix = AVMutableAudioMix(); mix?.inputParameters = params }
        }
        let renderer = VERenderer(state: state, source: info.naturalSize, output: output,
                                  timeOffset: trimmed ? r.start.seconds : 0, duration: info.duration,
                                  track: info.track, backgroundImage: backgroundImage)
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = VECompositor.self
        vc.renderSize = output
        vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(15, min(120, info.fps.rounded()))))
        vc.instructions = [VEInstruction(timeRange: CMTimeRange(start: .zero, duration: r.duration), trackID: v.trackID, renderer: renderer)]
        return VEBuilt(asset: comp, videoComposition: vc, audioMix: mix, renderer: renderer)
    }

    static func exportSize(info: VESourceInfo, state: VEEditState, resolution: VEResolution? = nil) -> CGSize {
        VEGeometry.scaled(VEGeometry.canvasSize(source: info.naturalSize, aspect: state.aspect), resolution: resolution ?? state.resolution)
    }

    /// Render the edited video to an mp4 file.
    static func exportMP4(info: VESourceInfo, state: VEEditState, backgroundImage: CGImage?, to url: URL,
                          resolution: VEResolution? = nil) async throws {
        let size = exportSize(info: info, state: state, resolution: resolution)
        let built = try await build(info: info, state: state, output: size, trimmed: true, backgroundImage: backgroundImage)
        guard let session = AVAssetExportSession(asset: built.asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw NSError(domain: "Lenscap.VE", code: 3, userInfo: [NSLocalizedDescriptionKey: "Export unavailable"])
        }
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix
        session.shouldOptimizeForNetworkUse = true
        try? FileManager.default.removeItem(at: url)
        try await session.export(to: url, as: .mp4)
    }
}
