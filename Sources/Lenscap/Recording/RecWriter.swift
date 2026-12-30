import AppKit
import AVFoundation
import ScreenCaptureKit
import UniformTypeIdentifiers
import ApplicationServices

struct RecError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

// MARK: - Writer (SCStream -> AVAssetWriter H.264 mp4, with pause support)

/// Options for one recording file.
struct RecWriterOptions {
    var width: Int
    var height: Int
    var fps: Int
    var bitrate: Int
    var systemAudio: Bool
    var microphone: Bool
    /// Unique ID of the mic SCStream records (nil = system default), used to pick the encoder format.
    var micDeviceID: String? = nil
    /// Downmix audio to one channel.
    var mono: Bool = false
}

/// Receives ScreenCaptureKit samples on `queue` and writes an H.264/AAC mp4.
/// System audio and microphone are written as two separate AAC tracks (mixed down afterwards unless the user wants
/// separate tracks). Pausing drops samples and shifts later timestamps back so the file has no gap.
final class RecWriter: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "app.lenscap.recording.writer", qos: .userInitiated)
    let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let systemInput: AVAssetWriterInput?
    private let micInput: AVAssetWriterInput?

    private var sessionStarted = false
    private var paused = false
    private var pauseStart: CMTime = .invalid
    private var offset: CMTime = .zero
    private var lastVideoPTS: CMTime = .invalid
    private var lastPixelBuffer: CVPixelBuffer?
    private var finished = false

    // Timeline bookkeeping (host-clock seconds) used to place cursor/keystroke events on the video timeline.
    private(set) var firstFrameHost: Double?
    private(set) var pauseIntervals: [(Double, Double)] = []
    private var openPauseHost: Double?

    /// Microphone level 0...1, delivered on the main queue ~12×/s.
    var onMicLevel: ((Float) -> Void)?
    private var lastLevelHost: Double = 0

    init(url: URL, options o: RecWriterOptions) throws {
        self.url = url
        try? FileManager.default.removeItem(at: url)
        let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
        w.shouldOptimizeForNetworkUse = true

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: o.width,
            AVVideoHeightKey: o.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: o.bitrate,
                AVVideoExpectedSourceFrameRateKey: o.fps,
                AVVideoMaxKeyFrameIntervalKey: o.fps * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        v.expectsMediaDataInRealTime = true
        guard w.canAdd(v) else { throw RecError("Can't encode \(o.width)×\(o.height) video") }
        w.add(v)

        func audioInput(channels: Int, sampleRate: Double) -> AVAssetWriterInput? {
            let s: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels >= 2 ? 160_000 : 96_000,
            ]
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: s)
            i.expectsMediaDataInRealTime = true
            guard w.canAdd(i) else { return nil }
            w.add(i)
            return i
        }
        systemInput = o.systemAudio ? audioInput(channels: o.mono ? 1 : 2, sampleRate: 48_000) : nil
        if o.microphone {
            let (ch, rate) = RecWriter.micFormat(deviceID: o.micDeviceID)
            micInput = audioInput(channels: o.mono ? 1 : ch, sampleRate: rate)
        } else { micInput = nil }

        writer = w
        videoInput = v
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: nil)
        super.init()
        guard writer.startWriting() else { throw writer.error ?? RecError("Couldn't start the video writer") }
    }

    /// Channel count / sample rate of the microphone (what SCStream delivers for `.microphone`).
    static func micFormat(deviceID: String?) -> (Int, Double) {
        let dev = deviceID.flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .audio)
        guard let dev, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(dev.activeFormat.formatDescription)?.pointee
        else { return (1, 48_000) }
        let ch = max(1, min(2, Int(asbd.mChannelsPerFrame)))
        let rate = asbd.mSampleRate > 0 ? min(48_000, asbd.mSampleRate) : 48_000
        return (ch, rate)
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finished, sampleBuffer.isValid, writer.status == .writing else { return }
        switch type {
        case .screen: handleVideo(sampleBuffer)
        case .audio: handleAudio(sampleBuffer, input: systemInput)
        case .microphone:
            meter(sampleBuffer)
            handleAudio(sampleBuffer, input: micInput)
        @unknown default: break
        }
    }

    private func handleVideo(_ sb: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first, let raw = info[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete,
              let pb = sb.imageBuffer else { return }
        if paused { return }
        let pts = sb.presentationTimeStamp - offset
        if !sessionStarted {
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            firstFrameHost = sb.presentationTimeStamp.seconds
        }
        if lastVideoPTS.isValid && pts <= lastVideoPTS { return }
        if videoInput.isReadyForMoreMediaData, adaptor.append(pb, withPresentationTime: pts) {
            lastVideoPTS = pts
            lastPixelBuffer = pb
        }
    }

    private func handleAudio(_ sb: CMSampleBuffer, input: AVAssetWriterInput?) {
        guard let input, sessionStarted, !paused else { return }
        guard let out = RecWriter.retimed(sb, by: offset) else { return }
        if input.isReadyForMoreMediaData { input.append(out) }
    }

    /// Peak level of a PCM buffer (float or int16), throttled to the main queue.
    private func meter(_ sb: CMSampleBuffer) {
        guard let cb = onMicLevel else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        guard now - lastLevelHost > 0.08 else { return }
        lastLevelHost = now
        guard let fmt = sb.formatDescription, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee else { return }
        var peak: Float = 0
        try? sb.withAudioBufferList { list, _ in
            for buf in list {
                guard let d = buf.mData else { continue }
                if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 {
                    let n = Int(buf.mDataByteSize) / 4
                    let p = d.assumingMemoryBound(to: Float.self)
                    for i in stride(from: 0, to: n, by: 4) { peak = max(peak, abs(p[i])) }
                } else if asbd.mBitsPerChannel == 16 {
                    let n = Int(buf.mDataByteSize) / 2
                    let p = d.assumingMemoryBound(to: Int16.self)
                    for i in stride(from: 0, to: n, by: 4) { peak = max(peak, Float(abs(Int32(p[i]))) / 32768) }
                }
            }
        }
        // Perceptual curve: -50 dB → 0, 0 dB → 1
        let db = 20 * log10(max(peak, 0.000_01))
        let level = max(0, min(1, (db + 50) / 50))
        DispatchQueue.main.async { cb(level) }
    }

    private static func retimed(_ sb: CMSampleBuffer, by off: CMTime) -> CMSampleBuffer? {
        if off == .zero { return sb }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return nil }
        var infos = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: count, arrayToFill: &infos, entriesNeededOut: &count)
        for i in infos.indices {
            infos[i].presentationTimeStamp = infos[i].presentationTimeStamp - off
            if infos[i].decodeTimeStamp.isValid { infos[i].decodeTimeStamp = infos[i].decodeTimeStamp - off }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: count,
                                              sampleTimingArray: &infos, sampleBufferOut: &out)
        return out
    }

    // MARK: Control

    func setPaused(_ p: Bool) {
        queue.async {
            guard p != self.paused else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if p {
                self.pauseStart = now
                self.openPauseHost = now.seconds
            } else if self.pauseStart.isValid {
                self.offset = self.offset + (now - self.pauseStart)
                if let s = self.openPauseHost { self.pauseIntervals.append((s, now.seconds)) }
                self.openPauseHost = nil
                self.pauseStart = .invalid
            }
            self.paused = p
        }
    }

    /// Map a host-clock time (seconds) onto the written video's timeline. nil = before the first frame or while paused.
    /// Only call after `finish()` returned.
    func videoTime(forHost h: Double) -> Double? {
        guard let start = firstFrameHost, h >= start else { return nil }
        if let open = openPauseHost, h >= open { return nil }
        var t = h - start
        for (a, b) in pauseIntervals {
            if h >= a && h < b { return nil }
            if b <= h { t -= (b - max(a, start)) }
        }
        return max(0, t)
    }

    /// Finalise the file. Returns the URL on success, nil if nothing was written or writing failed.
    func finish() async -> URL? {
        await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
            queue.async {
                self.finished = true
                self.onMicLevel = nil
                guard self.sessionStarted, self.writer.status == .writing else {
                    if self.writer.status == .writing { self.writer.cancelWriting() }
                    try? FileManager.default.removeItem(at: self.url)
                    cont.resume(returning: nil)
                    return
                }
                // Hold the last frame until the moment recording stopped so idle tails aren't cut off.
                let stopHost = (self.paused && self.pauseStart.isValid) ? self.pauseStart : CMClockGetTime(CMClockGetHostTimeClock())
                let end = stopHost - self.offset
                if let pb = self.lastPixelBuffer, end > self.lastVideoPTS {
                    var spins = 0
                    while !self.videoInput.isReadyForMoreMediaData && spins < 100 { usleep(2000); spins += 1 }
                    if self.videoInput.isReadyForMoreMediaData, self.adaptor.append(pb, withPresentationTime: end) {
                        self.lastVideoPTS = end
                    }
                }
                self.lastPixelBuffer = nil
                self.videoInput.markAsFinished()
                self.systemInput?.markAsFinished()
                self.micInput?.markAsFinished()
                self.writer.endSession(atSourceTime: self.lastVideoPTS)
                let w = self.writer, u = self.url
                w.finishWriting {
                    cont.resume(returning: w.status == .completed ? u : nil)
                }
            }
        }
    }
}

final class RecStreamDelegate: NSObject, SCStreamDelegate, @unchecked Sendable {
    private let onStop: (Error) -> Void
    init(onStop: @escaping (Error) -> Void) { self.onStop = onStop }
    func stream(_ stream: SCStream, didStopWithError error: Error) { onStop(error) }
}

// MARK: - Sizing / bitrate

enum RecSizing {
    /// Clamp to what the H.264 encoder accepts (≤ 4096×2304, even dimensions) and to an optional max output height
    /// (`maxHeight` = 0 means original).
    static func encodable(width: CGFloat, height: CGFloat, maxHeight: Int = 0) -> (Int, Int) {
        var w = max(16, width), h = max(16, height)
        if maxHeight > 0, h > CGFloat(maxHeight) { w *= CGFloat(maxHeight) / h; h = CGFloat(maxHeight) }
        let long = max(w, h), short = min(w, h)
        let k = min(1, 4096 / long, 2304 / short)
        w *= k; h *= k
        return (max(16, Int(w) & ~1), max(16, Int(h) & ~1))
    }

    /// PrefKey.recMaxResolution → max output height in pixels (0 = original).
    static var maxHeightPref: Int {
        switch Prefs.string(PrefKey.recMaxResolution) {
        case "2160": return 2160
        case "1440": return 1440
        case "1080": return 1080
        case "720": return 720
        default: return 0
        }
    }

    static func bitrate(width: Int, height: Int, fps: Int, quality: Int) -> Int {
        let factor: Double = [0.04, 0.08, 0.14][max(0, min(2, quality))]
        let b = Double(width * height * max(1, fps)) * factor
        return Int(min(100_000_000, max(1_000_000, b)))
    }
}

// MARK: - Media post-processing

enum RecMedia {
    static func tempURL(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Lenscap-\(UUID().uuidString).\(ext)")
    }

    /// Re-export so multiple audio tracks (system + mic) are mixed down into one track every player understands.
    static func mixdownAudio(_ url: URL) async -> URL? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), tracks.count > 1,
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map { t in
            let p = AVMutableAudioMixInputParameters(track: t)
            p.setVolume(1, at: .zero)
            return p
        }
        session.audioMix = mix
        let out = tempURL("mp4")
        do { try await session.export(to: out, as: .mp4); return out } catch { return nil }
    }
}

// MARK: - GIF

enum RecGIF {
    /// Convert a video (optionally a sub-range) to a looping animated GIF.
    /// - quality: 0...1. ≥0.9 keeps full colour (ImageIO's own palette); lower values posterize with an ordered
    ///   (Bayer) dither first, which makes smaller files with visible but even banding.
    /// - optimize: merge consecutive identical frames into one frame with a longer delay.
    static func make(from url: URL, range: CMTimeRange?, fps: Int, maxWidth: Int, to out: URL,
                     quality: Double = Prefs.double(PrefKey.gifQuality),
                     optimize: Bool = Prefs.bool(PrefKey.gifOptimize)) async throws {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let r = range ?? CMTimeRange(start: .zero, duration: duration)
        let fps = max(1, min(50, fps))
        let total = max(1, Int((r.duration.seconds * Double(fps)).rounded(.down)))
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        if maxWidth > 0 { gen.maximumSize = CGSize(width: maxWidth, height: maxWidth * 8) }
        let tol = CMTime(value: 1, timescale: CMTimeScale(fps * 2))
        gen.requestedTimeToleranceBefore = tol
        gen.requestedTimeToleranceAfter = tol

        let times = (0..<total).map { i in r.start + CMTime(seconds: Double(i) / Double(fps), preferredTimescale: 6000) }
        let delay = 1.0 / Double(fps)
        let levels = quality >= 0.9 ? 0 : Int(4 + max(0, quality) * 28)   // per-channel levels

        // Decode, posterize and merge duplicates. Only distinct frames are kept (screen recordings dedupe heavily).
        var frames: [(CGImage, Double)] = []
        var previous: CGImage?
        var previousSig: [UInt8]?
        var produced = 0
        for await result in gen.images(for: times) {
            let img = (try? result.image) ?? previous
            produced += 1
            guard let decoded = img else { continue }
            previous = decoded
            // Compare the source frame (before dithering, so dither noise can't defeat de-duplication).
            if optimize {
                let sig = RecGIFQuant.signature(decoded)
                if let ps = previousSig, !frames.isEmpty, RecGIFQuant.same(ps, sig) {
                    frames[frames.count - 1].1 += delay
                    if produced >= total { break }
                    continue
                }
                previousSig = sig
            }
            let frame = levels > 0 ? (RecGIFQuant.posterize(decoded, levels: levels) ?? decoded) : decoded
            frames.append((frame, delay))
            if produced >= total { break }
        }
        if let img = previous {
            while produced < total {
                if optimize, !frames.isEmpty { frames[frames.count - 1].1 += delay } else { frames.append((img, delay)) }
                produced += 1
            }
        }
        guard !frames.isEmpty else { throw RecError("Couldn't decode video frames") }

        try? FileManager.default.removeItem(at: out)
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else {
            throw RecError("Couldn't create GIF")
        }
        let fileProps: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0,
                                                                            kCGImagePropertyGIFHasGlobalColorMap: levels > 0]]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)
        var wanted = 0.0, written = 0.0
        for (img, d) in frames {
            // GIF delays are whole centiseconds; carry the rounding error so the total duration stays exact.
            wanted += d
            let cs = max(0.02, ((wanted - written) * 100).rounded() / 100)
            written += cs
            let props: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: cs,
                                                                          kCGImagePropertyGIFUnclampedDelayTime: cs]]
            CGImageDestinationAddImage(dest, img, props as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else { throw RecError("Couldn't encode GIF") }
    }
}

/// Pixel helpers for GIF export.
enum RecGIFQuant {
    private static let bayer: [Float] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { ($0 + 0.5) / 16 - 0.5 }

    /// Reduce each channel to `levels` values with a 4×4 ordered dither.
    static func posterize(_ img: CGImage, levels: Int) -> CGImage? {
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = data.assumingMemoryBound(to: UInt8.self)
        let step = 255 / Float(max(2, levels) - 1)
        var lut = [[UInt8]](repeating: [UInt8](repeating: 0, count: 256), count: 16)
        for b in 0..<16 {
            for v in 0..<256 {
                let x = Float(v) + bayer[b] * step
                lut[b][v] = UInt8(max(0, min(255, (x / step).rounded() * step)))
            }
        }
        lut.withUnsafeBufferPointer { L in
            for y in 0..<h {
                let row = p + y * w * 4
                let by = (y & 3) * 4
                for x in 0..<w {
                    let t = L[by + (x & 3)]
                    let px = row + x * 4
                    px[0] = t[Int(px[0])]; px[1] = t[Int(px[1])]; px[2] = t[Int(px[2])]
                }
            }
        }
        return ctx.makeImage()
    }

    /// Small grayscale thumbnail used to detect duplicate frames.
    static func signature(_ img: CGImage) -> [UInt8] {
        let w = 160, h = max(1, Int(Double(img.height) * 160 / Double(max(1, img.width))))
        var buf = [UInt8](repeating: 0, count: w * h)
        buf.withUnsafeMutableBytes { raw in
            if let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                ctx.interpolationQuality = .low
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        return buf
    }

    static func same(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        for i in a.indices where abs(Int(a[i]) - Int(b[i])) > 3 { return false }
        return true
    }
}

// MARK: - Permissions

enum RecPermissions {
    static func mic() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    static func camera() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    /// Keystroke capture and the global Esc-to-stop need Accessibility. Prompts once if missing.
    @MainActor @discardableResult
    static func ensureAccessibility(reason: String) -> Bool {
        if AXIsProcessTrusted() { return true }
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        HUD.show(reason, symbol: "keyboard", duration: 3)
        return false
    }
}

// MARK: - Do Not Disturb (best effort via user Shortcuts)

enum RecDND {
    private static let onNames = ["Turn On Do Not Disturb", "Do Not Disturb On", "Lenscap DND On", "Enable Do Not Disturb"]
    private static let offNames = ["Turn Off Do Not Disturb", "Do Not Disturb Off", "Lenscap DND Off", "Disable Do Not Disturb"]

    /// Runs a matching Shortcut if the user has one; silently does nothing otherwise.
    static func set(_ on: Bool) {
        let candidates = on ? onNames : offNames
        DispatchQueue.global(qos: .utility).async {
            guard let list = run(["list"]) else { return }
            let names = list.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let match = candidates.first(where: { c in names.contains { $0.caseInsensitiveCompare(c) == .orderedSame } }) else { return }
            _ = run(["run", match])
        }
    }

    private static func run(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}
