import AppKit
import AVFoundation
import ScreenCaptureKit

/// `.studio` records with the real cursor hidden and opens the Video Editor afterwards, which re-renders a smooth
/// cursor and zooms from the CursorTrack sidecar.
enum RecordingFormat { case video, gif, studio }

/// Screen recording: selection → countdown → SCStream → AVAssetWriter mp4 (→ GIF) → Hub.deliver.
@MainActor
final class RecordingController {
    static let shared = RecordingController()

    private(set) var isRecording = false
    /// Called on start/stop and every second while recording: (isRecording, elapsedSeconds)
    var onStateChange: ((Bool, TimeInterval) -> Void)?
    private(set) var isPaused = false

    private enum Phase { case idle, selecting, countdown, recording, finishing }
    private var phase: Phase = .idle
    private var format: RecordingFormat = .video
    private var selection: SelectionResult?
    private var cancelRequested = false

    private var stream: SCStream?
    private var writer: RecWriter?
    private var streamDelegate: RecStreamDelegate?
    private var hasSystemAudio = false
    private var hasMic = false

    private var timer: Timer?
    private var accumulated: TimeInterval = 0
    private var segmentStart: Date?
    private var lastReportedSecond = -1

    private var clicks: RecClickOverlay?
    private var keys: RecKeystrokeOverlay?
    private var camera: RecCameraOverlay?
    private var bar: RecControlBar?
    private var border: RecBorderWindow?
    private var dimmer: RecDimmer?
    private var countdown: RecCountdown?
    private var escMonitors: [Any] = []
    private var desktopWasHidden: Bool?
    private var dndEnabled = false

    // Cursor track
    private var tracker: RecCursorTracker?

    private init() {}

    private var elapsed: TimeInterval {
        accumulated + (segmentStart.map { Date().timeIntervalSince($0) } ?? 0)
    }

    // MARK: - Public API

    /// Shows the selection overlay (adjustable, [Record], area or window; Return with no selection = fullscreen)
    /// unless a selection is given. Calling while recording stops the recording.
    func start(format: RecordingFormat, selection: SelectionResult? = nil) {
        switch phase {
        case .recording: stop(); return
        case .idle: break
        default: return
        }
        self.format = format
        if let selection { prepare(selection); return }
        var o = SelectionOptions()
        o.mode = .areaOrWindow
        o.adjustable = true
        o.freeze = false
        o.showMagnifier = false
        let title = format == .gif ? "Record GIF" : (format == .studio ? "Record Studio" : "Record")
        o.actions = [SelectionAction("record", title, format == .gif ? "photo.on.rectangle.angled" : "record.circle")]
        o.hint = "Drag to select an area · Return for fullscreen · Space for window mode · Esc to cancel"
        if Prefs.bool(PrefKey.recRememberSelection) {
            let s = Prefs.string(PrefKey.recLastRect)
            let last = s.isEmpty ? Prefs.lastAreaRect : NSRectFromString(s)
            if let last, NSScreen.screens.contains(where: { $0.frame.intersects(last) }) { o.initialRect = last }
        }
        phase = .selecting
        SelectionOverlay.begin(o) { [weak self] result in
            guard let self else { return }
            self.phase = .idle
            guard let result else { return }
            self.prepare(result)
        }
    }

    func startFullscreen(format: RecordingFormat) {
        guard phase == .idle else { if phase == .recording { stop() }; return }
        self.format = format
        let s = NSScreen.underMouse
        prepare(SelectionResult(screen: s, rect: s.frame, windowID: nil, frozenImage: nil, scale: s.backingScaleFactor,
                                frozen: false, action: "record"))
    }

    /// Finish and deliver.
    func stop() {
        switch phase {
        case .selecting: SelectionOverlay.cancelActive()
        case .countdown: cancelRequested = true; countdown?.cancel(); finishCancelledCountdown()
        case .recording: Task { await finish(discard: false) }
        default: break
        }
    }

    /// Discard the recording.
    func cancel() {
        switch phase {
        case .selecting: SelectionOverlay.cancelActive()
        case .countdown: cancelRequested = true; countdown?.cancel(); finishCancelledCountdown()
        case .recording: Task { await finish(discard: true) }
        default: break
        }
    }

    func togglePause() {
        guard phase == .recording, let writer else { return }
        isPaused.toggle()
        writer.setPaused(isPaused)
        if isPaused {
            accumulated = elapsed
            segmentStart = nil
        } else {
            segmentStart = Date()
        }
        bar?.setPaused(isPaused)
    }

    func restart() {
        guard phase == .recording, let sel = selection else { return }
        Task {
            await finish(discard: true, quiet: true)
            prepare(sel)
        }
    }

    // MARK: - Flow

    private func isFullscreen(_ sel: SelectionResult) -> Bool {
        sel.windowID == nil && sel.rect.integral == sel.screen.frame.integral
    }

    /// The recorded area in Cocoa global coordinates (window frame for window recordings).
    private func captureRegion(_ sel: SelectionResult) -> CGRect {
        if let wid = sel.windowID, let w = ScreenCapturer.onScreenWindows().first(where: { $0.id == wid }) {
            return Geometry.cocoaRect(fromCG: w.frame)
        }
        return isFullscreen(sel) ? sel.screen.frame : sel.rect.intersection(sel.screen.frame)
    }

    private func prepare(_ sel: SelectionResult) {
        guard ScreenCapturer.hasPermission else {
            ScreenCapturer.requestPermission()
            HUD.show("Allow Screen Recording for Lenscap in System Settings", symbol: "lock.shield", duration: 3)
            return
        }
        phase = .countdown
        cancelRequested = false
        selection = sel
        Prefs.set(NSStringFromRect(sel.rect), PrefKey.recLastRect)
        if sel.windowID == nil { Prefs.lastAreaRect = sel.rect }
        installEscMonitors()
        let region = captureRegion(sel)
        Task {
            if Prefs.bool(PrefKey.recMic), !(await RecPermissions.mic()) {
                HUD.show("Microphone access denied, recording without mic", symbol: "mic.slash", duration: 2.5)
            }
            if cancelRequested { return }
            if Prefs.bool(PrefKey.recCamera), sel.windowID == nil {
                if await RecPermissions.camera(), let cam = RecCameraOverlay(region: region) {
                    camera = cam
                    cam.show()
                } else {
                    HUD.show("Camera unavailable", symbol: "video.slash", duration: 2)
                }
            }
            if Prefs.bool(PrefKey.recShowKeystrokes) {
                RecPermissions.ensureAccessibility(reason: "Allow Accessibility for Lenscap to show keystrokes")
            }
            if cancelRequested { return }
            if !isFullscreen(sel) {
                if Prefs.bool(PrefKey.recDimScreen) {
                    let d = RecDimmer(region: region)
                    dimmer = d
                    d.show()
                }
                if sel.windowID == nil {
                    let b = RecBorderWindow(region: region)
                    border = b
                    b.show()
                }
            }
            let seconds = Prefs.bool(PrefKey.recShowCountdown) ? max(0, Prefs.int(PrefKey.recCountdown)) : 0
            let cd = RecCountdown(seconds: seconds, region: region)
            countdown = cd
            cd.run { [self] in
                guard !self.cancelRequested else { return }
                self.countdown = nil
                Task { await self.beginCapture() }
            }
        }
    }

    private func finishCancelledCountdown() {
        countdown = nil
        teardownOverlays()
        restoreEnvironment()
        phase = .idle
        cancelRequested = false
    }

    private func beginCapture() async {
        guard let sel = selection else { phase = .idle; return }
        let region = captureRegion(sel)
        if Prefs.bool(PrefKey.recHideDesktopIcons), desktopWasHidden == nil {
            desktopWasHidden = Hub.desktopIconsHidden()
            Hub.setDesktopIconsHidden(true)
        }
        if Prefs.bool(PrefKey.recDoNotDisturb), !dndEnabled {
            dndEnabled = true
            RecDND.set(true)
        }
        // Studio Mode re-renders the cursor and clicks in the editor, so no baked-in click rings.
        if Prefs.bool(PrefKey.recShowClicks), format != .studio, clicks == nil, sel.windowID == nil {
            let c = RecClickOverlay(screen: sel.screen)
            clicks = c
            c.start()
        }
        if Prefs.bool(PrefKey.recShowKeystrokes), keys == nil, sel.windowID == nil {
            let k = RecKeystrokeOverlay(region: region)
            keys = k
            k.start()
        }
        // Give the window server a moment so our overlay windows show up in SCShareableContent.
        try? await Task.sleep(nanoseconds: 120_000_000)
        let videoSize: CGSize
        do {
            videoSize = try await startStream(sel)
        } catch {
            HUD.show("Couldn't start recording: \(error.localizedDescription)", symbol: "exclamationmark.triangle", duration: 3)
            teardownOverlays()
            restoreEnvironment()
            phase = .idle
            return
        }
        if format != .gif {
            let t = RecCursorTracker(region: region, videoSize: videoSize, cursorHidden: format == .studio)
            tracker = t
            t.start()
        }
        phase = .recording
        isRecording = true
        isPaused = false
        accumulated = 0
        segmentStart = Date()
        lastReportedSecond = 0
        if Prefs.bool(PrefKey.recShowControls) { showControlBar(sel, region: region) }
        startTimer()
        onStateChange?(true, 0)
    }

    private func overlayWindowIDs() -> Set<CGWindowID> {
        var ids = Set<CGWindowID>()
        for w in [clicks?.window, keys?.window, camera?.window] {
            if let w, w.windowNumber > 0 { ids.insert(CGWindowID(w.windowNumber)) }
        }
        return ids
    }

    /// Starts capture. Returns the output video size in pixels.
    private func startStream(_ sel: SelectionResult) async throws -> CGSize {
        let content = try await ScreenCapturer.content()
        let fps = max(1, min(120, Prefs.int(PrefKey.recFPS)))
        let filter: SCContentFilter
        let pointSize: CGSize
        var sourceRect: CGRect?
        if let wid = sel.windowID, let w = content.windows.first(where: { $0.windowID == wid }) {
            filter = SCContentFilter(desktopIndependentWindow: w)
            pointSize = filter.contentRect.size
        } else {
            guard let display = ScreenCapturer.display(sel.displayID, in: content) ?? content.displays.first else {
                throw RecError("No display to record")
            }
            let ids = overlayWindowIDs()
            let excepted = content.windows.filter { ids.contains($0.windowID) }
            filter = SCContentFilter(display: display, excludingApplications: ScreenCapturer.ownApp(in: content),
                                     exceptingWindows: excepted)
            let full = CGRect(x: 0, y: 0, width: CGFloat(display.width), height: CGFloat(display.height))
            let r = sel.displayRect.intersection(full)
            if isFullscreen(sel) || r.isNull || r.width < 4 || r.height < 4 {
                pointSize = full.size
            } else {
                sourceRect = r
                pointSize = r.size
            }
        }
        let scale: CGFloat = Prefs.bool(PrefKey.recRetina) ? CGFloat(filter.pointPixelScale) : 1
        let (w, h) = RecSizing.encodable(width: pointSize.width * scale, height: pointSize.height * scale,
                                         maxHeight: RecSizing.maxHeightPref)

        let cfg = SCStreamConfiguration()
        cfg.width = w
        cfg.height = h
        if let sourceRect { cfg.sourceRect = sourceRect }
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        cfg.queueDepth = 8
        cfg.showsCursor = format == .studio ? false : Prefs.bool(PrefKey.recShowCursor)
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        cfg.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        cfg.scalesToFit = true
        cfg.preservesAspectRatio = true

        let isGIF = format == .gif
        let sys = Prefs.bool(PrefKey.recSystemAudio) && !isGIF
        let mic = Prefs.bool(PrefKey.recMic) && !isGIF && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let mono = Prefs.bool(PrefKey.recAudioMono)
        cfg.capturesAudio = sys
        if sys {
            cfg.sampleRate = 48_000
            cfg.channelCount = mono ? 1 : 2
            cfg.excludesCurrentProcessAudio = true
        }
        cfg.captureMicrophone = mic
        var micID: String?
        if mic {
            let pref = Prefs.string(PrefKey.recMicDevice)
            let dev = (!pref.isEmpty ? AVCaptureDevice(uniqueID: pref) : nil) ?? AVCaptureDevice.default(for: .audio)
            micID = dev?.uniqueID
            if let micID { cfg.microphoneCaptureDeviceID = micID }
        }

        let url = RecMedia.tempURL("mp4")
        let bitrate = RecSizing.bitrate(width: w, height: h, fps: fps, quality: Prefs.int(PrefKey.recQuality))
        let writer = try RecWriter(url: url, options: RecWriterOptions(width: w, height: h, fps: fps, bitrate: bitrate,
                                                                       systemAudio: sys, microphone: mic,
                                                                       micDeviceID: micID, mono: mono))
        if mic { writer.onMicLevel = { [weak self] l in MainActor.assumeIsolated { self?.bar?.setMicLevel(l) } } }
        let delegate = RecStreamDelegate { [weak self] error in
            Task { @MainActor in self?.streamDidStop(error) }
        }
        let stream = SCStream(filter: filter, configuration: cfg, delegate: delegate)
        try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.queue)
        if sys { try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.queue) }
        if mic { try stream.addStreamOutput(writer, type: .microphone, sampleHandlerQueue: writer.queue) }
        if Prefs.bool(PrefKey.playSound) { Sound.beginRecord() }
        try await stream.startCapture()
        self.stream = stream
        self.writer = writer
        self.streamDelegate = delegate
        hasSystemAudio = sys
        hasMic = mic
        return CGSize(width: w, height: h)
    }

    private func streamDidStop(_ error: Error) {
        // e.g. the captured window closed or the user stopped sharing from the system menu: keep what we have.
        guard phase == .recording else { return }
        Task { await finish(discard: false) }
    }

    private func finish(discard: Bool, quiet: Bool = false) async {
        guard phase == .recording, let writer else { return }
        phase = .finishing
        timer?.invalidate()
        timer = nil
        let total = elapsed
        let fmt = format
        let mixNeeded = hasSystemAudio && hasMic && !Prefs.bool(PrefKey.recAudioSeparateTracks)
        let track = tracker
        track?.stop()
        tracker = nil
        isRecording = false
        isPaused = false
        if let stream { try? await stream.stopCapture() }
        stream = nil
        streamDelegate = nil
        self.writer = nil
        teardownOverlays()
        restoreEnvironment()
        if Prefs.bool(PrefKey.playSound) && !quiet { Sound.endRecord() }
        onStateChange?(false, total)

        let result = await writer.finish()
        phase = .idle
        guard let url = result else {
            if !discard { HUD.show("Recording failed (no frames captured)", symbol: "exclamationmark.triangle", duration: 2.5) }
            return
        }
        if discard {
            try? FileManager.default.removeItem(at: url)
            if !quiet { HUD.show("Recording discarded", symbol: "trash") }
            return
        }
        var final = url
        if mixNeeded {
            HUD.show("Finishing recording…", symbol: "waveform", duration: 20)
            if let mixed = await RecMedia.mixdownAudio(url) {
                try? FileManager.default.removeItem(at: url)
                final = mixed
            }
        }
        if fmt == .gif {
            HUD.show("Creating GIF…", symbol: "photo.stack", duration: 60)
            let gif = RecMedia.tempURL("gif")
            do {
                try await RecGIF.make(from: final, range: nil, fps: Prefs.int(PrefKey.gifFPS),
                                      maxWidth: Prefs.int(PrefKey.gifMaxWidth), to: gif)
                try? FileManager.default.removeItem(at: final)
                Hub.deliver(fileAt: gif, kind: .gif)
            } catch {
                HUD.show("GIF conversion failed, saved video instead", symbol: "exclamationmark.triangle", duration: 2.5)
                Hub.deliver(fileAt: final, kind: .video)
            }
            return
        }
        // Cursor/click/keystroke timeline next to the mp4 before delivery moves it.
        track?.makeTrack(writer: writer).save(for: final)
        deliverVideo(final, openEditor: fmt == .studio)
    }

    /// Hub.deliver moves the mp4 but not its sidecar, and may open the editor immediately, so suppress its
    /// auto-open, move the sidecar, then open the editor ourselves.
    private func deliverVideo(_ url: URL, openEditor studio: Bool) {
        let autoOpen = Prefs.bool(PrefKey.recOpenEditorAfter)
        if autoOpen { Prefs.set(false, PrefKey.recOpenEditorAfter) }
        let item = Hub.deliver(fileAt: url, kind: .video)
        if autoOpen { Prefs.set(true, PrefKey.recOpenEditorAfter) }
        guard let item else { return }
        if item.url != url, FileManager.default.fileExists(atPath: CursorTrack.url(for: url).path) {
            CursorTrack.move(from: url, to: item.url)
        }
        if studio || autoOpen { Hub.editVideo(item.url) }
    }

    // MARK: - UI pieces

    private func showControlBar(_ sel: SelectionResult, region: CGRect) {
        let b = RecControlBar(showMicMeter: hasMic)
        b.onStop = { [weak self] in self?.stop() }
        b.onCancel = { [weak self] in self?.cancel() }
        b.onPause = { [weak self] in self?.togglePause() }
        b.onRestart = { [weak self] in self?.restart() }
        b.setTime(0)
        b.place(region: region, screen: sel.screen)
        bar = b
    }

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard phase == .recording else { return }
        let e = elapsed
        bar?.setTime(e)
        let s = Int(e)
        if s != lastReportedSecond {
            lastReportedSecond = s
            onStateChange?(true, e)
        }
    }

    private func installEscMonitors() {
        removeEscMonitors()
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            MainActor.assumeIsolated { if e.keyCode == 53 { self?.stop() } }
        }) { escMonitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            var consumed = false
            MainActor.assumeIsolated {
                if e.keyCode == 53, let self, self.phase == .recording || self.phase == .countdown {
                    self.stop(); consumed = true
                }
            }
            return consumed ? nil : e
        }) { escMonitors.append(l) }
    }

    private func removeEscMonitors() {
        escMonitors.forEach(NSEvent.removeMonitor)
        escMonitors.removeAll()
    }

    private func teardownOverlays() {
        clicks?.stop(); clicks = nil
        keys?.stop(); keys = nil
        camera?.close(); camera = nil
        bar?.close(); bar = nil
        border?.close(); border = nil
        dimmer?.close(); dimmer = nil
        countdown?.cancel(); countdown = nil
        removeEscMonitors()
    }

    private func restoreEnvironment() {
        if let prev = desktopWasHidden {
            Hub.setDesktopIconsHidden(prev)
            desktopWasHidden = nil
        }
        if dndEnabled {
            RecDND.set(false)
            dndEnabled = false
        }
    }
}

// MARK: - Cursor / click / keystroke timeline

/// Samples the pointer at ~60 Hz and logs clicks/keys with host-clock timestamps; converted to video time at the end.
@MainActor
final class RecCursorTracker {
    private struct Raw { var host: Double; var p: CGPoint; var kind: CursorTrack.Event.Kind; var label: String? }
    private let region: CGRect
    private let videoSize: CGSize
    private let cursorHidden: Bool
    private var raw: [Raw] = []
    private var timer: Timer?
    private var monitors: [Any] = []
    private var lastPoint: CGPoint?

    init(region: CGRect, videoSize: CGSize, cursorHidden: Bool) {
        self.region = region
        self.videoSize = videoSize
        self.cursorHidden = cursorHidden
    }

    private static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    func start() {
        sample(force: true)
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample(force: false) }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let mouse: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]
        let handler: (NSEvent) -> Void = { [weak self] e in
            MainActor.assumeIsolated {
                guard let self else { return }
                let kind: CursorTrack.Event.Kind
                switch e.type {
                case .leftMouseDown: kind = .down
                case .leftMouseUp: kind = .up
                case .rightMouseDown: kind = .rightDown
                case .rightMouseUp: kind = .rightUp
                case .keyDown: kind = .key
                default: return
                }
                let label = kind == .key ? RecKeystrokeOverlay.describe(e).text : nil
                self.raw.append(Raw(host: Self.now, p: NSEvent.mouseLocation, kind: kind, label: label))
            }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mouse.union(.keyDown), handler: handler) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mouse.union(.keyDown), handler: { e in handler(e); return e }) { monitors.append(l) }
    }

    private func sample(force: Bool) {
        let p = NSEvent.mouseLocation
        if !force, let lp = lastPoint, abs(lp.x - p.x) < 0.25, abs(lp.y - p.y) < 0.25 { return }
        lastPoint = p
        raw.append(Raw(host: Self.now, p: p, kind: .move, label: nil))
    }

    func stop() {
        timer?.invalidate(); timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    /// Convert to video time/pixels. Call after `writer.finish()`.
    func makeTrack(writer: RecWriter) -> CursorTrack {
        let kx = videoSize.width / max(1, region.width), ky = videoSize.height / max(1, region.height)
        var track = CursorTrack(videoWidth: Double(videoSize.width), videoHeight: Double(videoSize.height),
                                pixelsPerPoint: Double(kx), cursorHidden: cursorHidden)
        var lastBefore: Raw?   // most recent position before the first frame, re-stamped at t = 0
        for r in raw {
            guard let t = writer.videoTime(forHost: r.host) else {
                if writer.firstFrameHost.map({ r.host < $0 }) ?? false, r.kind == .move { lastBefore = r }
                continue
            }
            if let b = lastBefore, track.events.isEmpty {
                track.events.append(event(b, t: 0, kx: kx, ky: ky))
                lastBefore = nil
            }
            track.events.append(event(r, t: t, kx: kx, ky: ky))
        }
        if track.events.isEmpty, let b = lastBefore { track.events.append(event(b, t: 0, kx: kx, ky: ky)) }
        return track
    }

    private func event(_ r: Raw, t: Double, kx: CGFloat, ky: CGFloat) -> CursorTrack.Event {
        CursorTrack.Event(t: (t * 1000).rounded() / 1000,
                          x: Double((r.p.x - region.minX) * kx), y: Double((region.maxY - r.p.y) * ky),
                          kind: r.kind, label: r.label)
    }
}
