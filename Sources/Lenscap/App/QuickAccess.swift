import AppKit
import AVFoundation
import Quartz
import UniformTypeIdentifiers

/// Floating thumbnail cards shown in a screen corner after every capture.
@MainActor
final class QuickAccess {
    static let shared = QuickAccess()
    private(set) var cards: [QACard] = []
    private var recentlyClosed: [CapturedItem] = []
    private(set) var hiddenTemporarily = false

    func show(_ item: CapturedItem) {
        if hiddenTemporarily { setHidden(false) }
        let card = QACard(item: item, owner: self)
        cards.append(card)
        if cards.count > 8 { close(cards.first!, animated: false) }
        layout(newcomer: card)
    }

    func restoreLast() {
        while let item = recentlyClosed.popLast() {
            if FileManager.default.fileExists(atPath: item.url.path) { show(item); return }
        }
        HUD.show("Nothing to restore", symbol: "tray")
    }

    var hasRecentlyClosed: Bool { !recentlyClosed.isEmpty }

    func setHidden(_ hidden: Bool) {
        hiddenTemporarily = hidden
        for c in cards { hidden ? c.orderOut(nil) : c.orderFrontRegardless() }
    }

    func closeAll() { for c in cards { close(c, animated: true) } }

    func close(_ card: QACard, animated: Bool, direction: CGFloat = 0) {
        guard let i = cards.firstIndex(where: { $0 === card }) else { return }
        cards.remove(at: i)
        recentlyClosed.append(card.item)
        if recentlyClosed.count > 20 { recentlyClosed.removeFirst() }
        card.stopTimer()
        if animated {
            let right = Prefs.string(PrefKey.qaPosition) == "right"
            let dx = direction != 0 ? direction * 420 : (right ? 320 : -320)
            if let layer = card.contentView?.layer {
                let slide = CABasicAnimation(keyPath: "transform.translation.x")
                slide.fromValue = 0; slide.toValue = dx; slide.duration = 0.22
                slide.timingFunction = CAMediaTimingFunction(name: .easeIn)
                slide.fillMode = .forwards; slide.isRemovedOnCompletion = false
                layer.add(slide, forKey: "slideOut")
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                card.animator().alphaValue = 0
            }, completionHandler: { MainActor.assumeIsolated { card.orderOut(nil); card.contentView?.layer?.removeAllAnimations() } })
        } else { card.orderOut(nil) }
        layout(newcomer: nil)
    }

    func update(_ card: QACard, url: URL, saved: Bool) {
        card.item.url = url
        card.item.savedToUserFolder = saved
    }

    var targetScreen: NSScreen {
        (UserDefaults.standard.object(forKey: PrefKey.qaMoveToActiveScreen) as? Bool ?? true) ? NSScreen.underMouse : (NSScreen.main ?? NSScreen.underMouse)
    }

    /// Stack newest at the bottom of the chosen corner.
    func layout(newcomer: QACard?) {
        let vf = targetScreen.visibleFrame
        let right = Prefs.string(PrefKey.qaPosition) == "right"
        var y = vf.minY + 16
        for c in cards.reversed() {
            let size = c.frame.size
            let x = right ? vf.maxX - size.width - 16 : vf.minX + 16
            let target = NSRect(origin: NSPoint(x: x, y: y), size: size)
            if c === newcomer {
                c.setFrame(target, display: false)
                c.alphaValue = 0
                if !hiddenTemporarily { c.orderFrontRegardless() }
                if let layer = c.contentView?.layer {
                    let slide = CABasicAnimation(keyPath: "transform.translation.x")
                    slide.fromValue = right ? size.width + 30 : -(size.width + 30)
                    slide.toValue = 0
                    slide.duration = 0.32
                    slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                    layer.add(slide, forKey: "slideIn")
                }
                NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.2; c.animator().alphaValue = 1 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { c.alphaValue = 1 }
            } else if c.frame.origin != target.origin {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.2
                    ctx.allowsImplicitAnimation = true
                    c.setFrame(target, display: true, animate: true)
                }
            }
            y += size.height + 12
            if y > vf.maxY - 80 { break }
        }
    }
}

// MARK: - Card window

final class QACard: NSPanel, QLPreviewPanelDataSource {
    var item: CapturedItem
    weak var owner: QuickAccess?
    private var timer: Timer?
    private(set) var hovering = false
    let cardView: QACardView

    init(item: CapturedItem, owner: QuickAccess) {
        self.item = item
        self.owner = owner
        let width = QACard.cardWidth
        let still = item.kind == .video ? nil : QACard.loadImage(item.url)
        let height = QACard.height(for: still?.size ?? NSSize(width: 16, height: 10), width: width)
        cardView = QACardView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        cardView.card = self
        cardView.setImage(still, kind: item.kind)
        contentView = cardView
        if item.kind == .video { loadVideoInfo() }
        restartTimer()
    }

    override var canBecomeKey: Bool { true }

    static var cardWidth: CGFloat { CGFloat(max(150, min(400, Prefs.double(PrefKey.qaSize)))) }
    static func height(for s: NSSize, width: CGFloat) -> CGFloat {
        let aspect = s.height / max(s.width, 1)
        return max(96, min(width * 1.15, (width * aspect).rounded()))
    }

    static func loadImage(_ url: URL) -> NSImage? {
        guard let img = NSImage(contentsOf: url) else { return nil }
        if let rep = img.representations.first, rep.pixelsWide > 0 {
            // Use pixel aspect for sizing; NSImage.size can be odd for DPI-tagged files.
            img.size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        return img
    }

    private func loadVideoInfo() {
        let url = item.url
        Task { @MainActor in
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 900, height: 900)
            let dur = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) } ?? 0
            var cg: CGImage?
            if let r = try? await gen.image(at: CMTime(seconds: min(0.2, max(0, dur / 2)), preferredTimescale: 600)) { cg = r.image }
            let img = cg.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            self.cardView.setImage(img, kind: .video)
            self.cardView.setDuration(dur)
            if let img { self.resize(for: img.size) }
        }
    }

    func resize(for size: NSSize) {
        let h = QACard.height(for: size, width: frame.width)
        guard abs(h - frame.height) > 0.5 else { return }
        setFrame(NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: h), display: true)
        cardView.frame = NSRect(x: 0, y: 0, width: frame.width, height: h)
        cardView.relayout()
        owner?.layout(newcomer: nil)
    }

    func restartTimer() {
        timer?.invalidate()
        guard Prefs.bool(PrefKey.qaAutoClose), !hovering else { return }
        timer = Timer.scheduledTimer(withTimeInterval: max(2, Prefs.double(PrefKey.qaAutoCloseSeconds)), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.autoClose() }
        }
    }
    func stopTimer() { timer?.invalidate(); timer = nil }
    func setHovering(_ h: Bool) { hovering = h; h ? stopTimer() : restartTimer() }

    private func autoClose() {
        if Prefs.string(PrefKey.qaAutoCloseAction) == "saveAndClose", !item.savedToUserFolder, let u = Output.saveToUserFolder(item) {
            owner?.update(self, url: u, saved: true)
        }
        owner?.close(self, animated: true)
    }

    private func finishAction(toast: String, symbol: String = "checkmark", closeKey: String? = PrefKey.qaCloseAfterAction) {
        let close = closeKey.map { UserDefaults.standard.object(forKey: $0) as? Bool ?? true } ?? false
        cardView.showToast(toast, symbol: symbol) { [weak self] in
            guard let self, close else { return }
            self.owner?.close(self, animated: true)
        }
    }

    // MARK: actions

    func doCopy() {
        let mode = Prefs.string(PrefKey.clipboardMode)
        if item.kind.isVideo { Output.copyFile(item.url) }
        else if let img = NSImage(contentsOf: item.url), let cg = ImageUtil.cgImage(img) {
            switch mode {
            case "file": Output.copyFile(item.url)
            case "image": Output.copy(image: cg)
            default: Output.copy(image: cg, fileURL: item.url)
            }
        }
        finishAction(toast: "Copied")
    }

    func doSave(chooseDestination: Bool = false) {
        if chooseDestination || Prefs.string(PrefKey.qaSaveBehavior) == "ask" {
            stopTimer()
            Output.saveAs(item.url)
            restartTimer()
            finishAction(toast: "Saved")
            return
        }
        if !item.savedToUserFolder, let u = Output.saveToUserFolder(item) { owner?.update(self, url: u, saved: true) }
        finishAction(toast: "Saved")
    }

    func doAnnotate() {
        if item.kind == .video { Hub.editVideo(item.url) }
        else if let img = NSImage(contentsOf: item.url) { Hub.annotate(img, item.url) }
        owner?.close(self, animated: true)
    }

    func doPin() {
        let img = item.kind == .video ? cardView.image : NSImage(contentsOf: item.url)
        if let img { Hub.pin(img) }
        owner?.close(self, animated: true)
    }

    func doUpload() {
        guard Uploader.isConfigured else {
            cardView.showToast("Set up uploads in Settings", symbol: "icloud.slash") {}
            return
        }
        stopTimer()
        cardView.showProgress(0)
        Uploader.upload(item.url, progress: { [weak self] p in self?.cardView.showProgress(p) }) { [weak self] link in
            guard let self else { return }
            if link != nil {
                self.finishAction(toast: "Link copied", closeKey: PrefKey.qaCloseAfterUploading)
            } else {
                self.cardView.showToast("Upload failed", symbol: "exclamationmark.icloud") {}
            }
            self.restartTimer()
        }
    }

    func doRotate(clockwise: Bool) {
        guard !item.kind.isVideo, item.kind != .gif, let src = CGImageSourceCreateWithURL(item.url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let ctx = ImageUtil.context(width: cg.height, height: cg.width) else { return }
        ctx.translateBy(x: CGFloat(cg.height) / 2, y: CGFloat(cg.width) / 2)
        ctx.rotate(by: clockwise ? -.pi / 2 : .pi / 2)
        ctx.draw(cg, in: CGRect(x: -CGFloat(cg.width) / 2, y: -CGFloat(cg.height) / 2, width: CGFloat(cg.width), height: CGFloat(cg.height)))
        guard let out = ctx.makeImage(), Output.write(out, to: item.url) else { return }
        let img = NSImage(cgImage: out, size: NSSize(width: out.width, height: out.height))
        cardView.setImage(img, kind: item.kind)
        resize(for: img.size)
    }

    func doQuickLook() {
        makeKey()
        guard let p = QLPreviewPanel.shared() else { return }
        p.dataSource = self
        p.currentPreviewItemIndex = 0
        p.reloadData()
        p.makeKeyAndOrderFront(nil)
    }

    func doReveal() { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
    func doOpen() { NSWorkspace.shared.open(item.url) }
    func doOpen(with app: URL) {
        NSWorkspace.shared.open([item.url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
    func doMail() { NSSharingService(named: .composeEmail)?.perform(withItems: [item.url]) }
    func doOCR() {
        if let img = item.kind == .video ? cardView.image : NSImage(contentsOf: item.url), let cg = ImageUtil.cgImage(img) { Hub.recognizeText(cg) }
    }
    func doDelete() {
        try? FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
        owner?.close(self, animated: true)
    }
    func doShare(from view: NSView) {
        NSSharingServicePicker(items: [item.url]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    // MARK: Quick Look

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { item.url as NSURL }
    }
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}

    // MARK: keyboard (after the card was clicked)

    override func keyDown(with e: NSEvent) {
        let cmd = e.modifierFlags.contains(.command)
        switch (e.charactersIgnoringModifiers ?? "").lowercased() {
        case "c" where cmd: doCopy()
        case "s" where cmd: doSave(chooseDestination: e.modifierFlags.contains(.option))
        case "e" where cmd: doAnnotate()
        case "p" where cmd: doPin()
        case "w" where cmd: owner?.close(self, animated: true)
        case " ": doQuickLook()
        default:
            if e.keyCode == 53 { owner?.close(self, animated: true) }
            else if e.keyCode == 51 && cmd { doDelete() }
            else { super.keyDown(with: e) }
        }
    }
}

// MARK: - Card content

final class QACardView: NSView, NSDraggingSource {
    weak var card: QACard?
    private(set) var image: NSImage?
    private let backdrop = NSVisualEffectView()
    private let imageView = QAImageView()
    private let scrim = NSView()
    private let copyPill = QAPillButton(title: "Copy")
    private let savePill = QAPillButton(title: "Save")
    private let pinButton = QARoundButton(symbol: "pin.fill", tip: "Pin to the Screen")
    private let closeButton = QARoundButton(symbol: "xmark", tip: "Close")
    private let editButton = QARoundButton(symbol: "pencil", tip: "Annotate")
    private let uploadButton = QARoundButton(symbol: "icloud.and.arrow.up.fill", tip: "Upload & Copy Link")
    private let playBadge = NSImageView()
    private let durationLabel = NSTextField(labelWithString: "")
    private let durationBG = NSView()
    private let toast = QAToastView()
    private var kind: CaptureKind = .area
    private var hover = false { didSet { updateHover() } }
    var forceHover = false { didSet { updateHover() } }
    private var downEvent: NSEvent?
    private var swipeAccum: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor

        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.appearance = NSAppearance(named: .darkAqua)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        imageView.wantsLayer = true
        scrim.wantsLayer = true
        scrim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor

        playBadge.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: "Video")?
            .withSymbolConfiguration(.init(pointSize: 30, weight: .regular).applying(.init(paletteColors: [.white, NSColor.black.withAlphaComponent(0.45)])))
        durationBG.wantsLayer = true
        durationBG.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        durationBG.layer?.cornerRadius = 8
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        durationLabel.textColor = .white
        durationLabel.alignment = .center

        for v in [backdrop, imageView, playBadge, durationBG, durationLabel, scrim, copyPill, savePill, pinButton, closeButton, editButton, uploadButton, toast] as [NSView] {
            addSubview(v)
        }
        copyPill.target = self; copyPill.action = #selector(copyTapped)
        savePill.target = self; savePill.action = #selector(saveTapped)
        pinButton.target = self; pinButton.action = #selector(pinTapped)
        closeButton.target = self; closeButton.action = #selector(closeTapped)
        editButton.target = self; editButton.action = #selector(editTapped)
        uploadButton.target = self; uploadButton.action = #selector(uploadTapped)
        toast.isHidden = true
        relayout()
        updateHover()
    }
    required init?(coder: NSCoder) { fatalError() }

    func setImage(_ img: NSImage?, kind: CaptureKind) {
        self.kind = kind
        image = img
        imageView.image = img
        let isVideo = kind == .video
        playBadge.isHidden = !isVideo
        durationBG.isHidden = !isVideo || durationLabel.stringValue.isEmpty
        durationLabel.isHidden = durationBG.isHidden
        editButton.toolTip = isVideo ? "Edit Video" : "Annotate"
        editButton.symbol = isVideo ? "scissors" : "pencil"
        updateHover()
    }

    func setDuration(_ seconds: Double) {
        guard seconds > 0 else { return }
        let s = Int(seconds.rounded())
        durationLabel.stringValue = String(format: "%d:%02d", s / 60, s % 60)
        durationBG.isHidden = kind != .video
        durationLabel.isHidden = durationBG.isHidden
        relayout()
    }

    func relayout() {
        let b = bounds
        backdrop.frame = b
        imageView.frame = b
        scrim.frame = b
        toast.frame = b
        let pw = min(96, b.width - 70)
        let compact = b.height < 120
        if compact {
            copyPill.frame = NSRect(x: b.midX - pw / 2 - 2 - 0, y: b.midY - 12, width: pw / 2 - 2, height: 24)
            copyPill.frame.origin.x = b.midX - (pw / 2 - 2) - 3
            savePill.frame = NSRect(x: b.midX + 3, y: b.midY - 12, width: pw / 2 - 2, height: 24)
        } else {
            copyPill.frame = NSRect(x: b.midX - pw / 2, y: b.midY + 3, width: pw, height: 24)
            savePill.frame = NSRect(x: b.midX - pw / 2, y: b.midY - 27, width: pw, height: 24)
        }
        let s: CGFloat = 22, m: CGFloat = 7
        pinButton.frame = NSRect(x: m, y: b.height - s - m, width: s, height: s)
        closeButton.frame = NSRect(x: b.width - s - m, y: b.height - s - m, width: s, height: s)
        editButton.frame = NSRect(x: m, y: m, width: s, height: s)
        uploadButton.frame = NSRect(x: b.width - s - m, y: m, width: s, height: s)
        playBadge.frame = NSRect(x: b.midX - 18, y: b.midY - 18, width: 36, height: 36)
        let dw = max(34, durationLabel.intrinsicContentSize.width + 12)
        durationBG.frame = NSRect(x: b.width - dw - 7, y: 7, width: dw, height: 16)
        durationLabel.frame = NSRect(x: durationBG.frame.minX, y: 8, width: dw, height: 13)
    }

    private func updateHover() {
        let on = hover || forceHover
        for v in [scrim, copyPill, savePill, pinButton, closeButton, editButton, uploadButton] as [NSView] { v.isHidden = !on }
        if kind == .video { playBadge.isHidden = on; durationBG.isHidden = on || durationLabel.stringValue.isEmpty; durationLabel.isHidden = durationBG.isHidden }
    }

    // MARK: toast & progress

    func showToast(_ text: String, symbol: String, then: @escaping () -> Void) {
        toast.configure(text: text, symbol: symbol, progress: nil)
        toast.alphaValue = 1
        toast.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; self.toast.animator().alphaValue = 0 },
                                                completionHandler: { MainActor.assumeIsolated { self.toast.isHidden = true; then() } })
        }
    }

    func showProgress(_ p: Double) {
        toast.configure(text: p < 0.999 ? "Uploading \(Int(p * 100))%" : "Finishing…", symbol: nil, progress: p)
        toast.alphaValue = 1
        toast.isHidden = false
    }

    // MARK: mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hover = true; card?.setHovering(true) }
    override func mouseExited(with event: NSEvent) { hover = false; card?.setHovering(false) }

    override func mouseDown(with event: NSEvent) {
        downEvent = event
        window?.makeKey()
    }
    override func mouseUp(with event: NSEvent) {
        if event.clickCount >= 2 { card?.doAnnotate() }
        downEvent = nil
    }
    override func rightMouseDown(with event: NSEvent) {
        NSMenu.popUpContextMenu(contextMenu(), with: event, for: self)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = downEvent, let card else { return }
        if hypot(event.locationInWindow.x - d.locationInWindow.x, event.locationInWindow.y - d.locationInWindow.y) < 4 { return }
        downEvent = nil
        let url = card.item.url
        let pbItem = NSPasteboardItem()
        pbItem.setString(url.absoluteString, forType: .fileURL)
        if !card.item.kind.isVideo, card.item.kind != .gif, let data = try? Data(contentsOf: url) {
            pbItem.setData(data, forType: url.pathExtension.lowercased() == "png" ? .png : NSPasteboard.PasteboardType(UTType.jpeg.identifier))
        }
        let di = NSDraggingItem(pasteboardWriter: pbItem)
        let dragImage = image ?? NSImage(size: bounds.size)
        let k = min(1, 150 / max(bounds.width, 1))
        let w = bounds.width * k, h = bounds.height * k
        let p = convert(event.locationInWindow, from: nil)
        di.setDraggingFrame(NSRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), contents: dragImage)
        let session = beginDraggingSession(with: [di], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        card.stopTimer()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic] : .copy
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard let c = card else { return }
        let keep = NSEvent.modifierFlags.contains(.option)
        let closeAfter = UserDefaults.standard.object(forKey: PrefKey.qaCloseAfterDragging) as? Bool ?? true
        if operation != [], closeAfter, !keep { c.owner?.close(c, animated: false) } else { c.restartTimer() }
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }
        if event.phase == .began { swipeAccum = 0 }
        swipeAccum += event.scrollingDeltaX
        if abs(swipeAccum) > 50, let c = card {
            swipeAccum = 0
            c.owner?.close(c, animated: true, direction: event.scrollingDeltaX > 0 ? -1 : 1)
        }
    }

    // MARK: buttons

    @objc private func copyTapped() { card?.doCopy() }
    @objc private func saveTapped() { card?.doSave(chooseDestination: NSEvent.modifierFlags.contains(.option)) }
    @objc private func pinTapped() { card?.doPin() }
    @objc private func closeTapped() { if let c = card { c.owner?.close(c, animated: true) } }
    @objc private func editTapped() { card?.doAnnotate() }
    @objc private func uploadTapped() { card?.doUpload() }

    // MARK: context menu

    func contextMenu() -> NSMenu {
        let m = NSMenu()
        let isVideo = kind == .video
        func add(_ title: String, _ sel: Selector, _ symbol: String? = nil, to menu: NSMenu? = nil) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            i.target = self
            if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            (menu ?? m).addItem(i)
        }
        add(isVideo ? "Open Video Editor…" : "Open Annotation Tool…", #selector(editTapped), isVideo ? "scissors" : "pencil.tip")
        add("Pin to the Screen", #selector(pinTapped), "pin")
        if !isVideo && kind != .gif {
            add("Rotate Left", #selector(rotateLeft), "rotate.left")
            add("Rotate Right", #selector(rotateRight), "rotate.right")
        }
        m.addItem(.separator())
        add("Upload & Copy Link", #selector(uploadTapped), "icloud.and.arrow.up")
        add("Quick Look", #selector(quickLookTapped), "eye")
        m.addItem(.separator())
        add("Show in Finder", #selector(reveal), "folder")
        let openWith = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        openWith.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)
        let sub = NSMenu()
        if let url = card?.item.url {
            let def = NSWorkspace.shared.urlForApplication(toOpen: url)
            var apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
            if let def { apps.removeAll { $0 == def }; apps.insert(def, at: 0) }
            for (n, app) in apps.prefix(14).enumerated() {
                let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
                let i = NSMenuItem(title: n == 0 && def != nil ? "\(name) (default)" : name, action: #selector(openWithApp(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = app
                let icon = NSWorkspace.shared.icon(forFile: app.path)
                icon.size = NSSize(width: 16, height: 16)
                i.image = icon
                sub.addItem(i)
                if n == 0 && def != nil && apps.count > 1 { sub.addItem(.separator()) }
            }
        }
        openWith.submenu = sub
        m.addItem(openWith)
        add("Open in Mail…", #selector(mail), "envelope")
        add("Share…", #selector(share), "square.and.arrow.up")
        add("Copy Text", #selector(ocr), "text.viewfinder")
        m.addItem(.separator())
        add("Move to Trash", #selector(trash), "trash")
        add("Temporarily Hide", #selector(tempHide), "eye.slash")
        add("Close", #selector(closeTapped), "xmark")
        add("Close All", #selector(closeAll))
        return m
    }

    @objc private func rotateLeft() { card?.doRotate(clockwise: false) }
    @objc private func rotateRight() { card?.doRotate(clockwise: true) }
    @objc private func quickLookTapped() { card?.doQuickLook() }
    @objc private func reveal() { card?.doReveal() }
    @objc private func openWithApp(_ s: NSMenuItem) { if let u = s.representedObject as? URL { card?.doOpen(with: u) } }
    @objc private func mail() { card?.doMail() }
    @objc private func share() { card?.doShare(from: self) }
    @objc private func ocr() { card?.doOCR() }
    @objc private func trash() { card?.doDelete() }
    @objc private func tempHide() { card?.owner?.setHidden(true) }
    @objc private func closeAll() { card?.owner?.closeAll() }
}

/// Image view that never swallows mouse events (so the card handles drag / clicks).
final class QAImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Controls

/// Light capsule ("Copy" / "Save").
final class QAPillButton: NSButton {
    private var hovering = false { didSet { needsDisplay = true } }
    private let label: String
    init(title: String) {
        label = title
        super.init(frame: .zero)
        isBordered = false
        self.title = ""
        setButtonType(.momentaryPushIn)
        toolTip = title == "Save" ? "Save (⌥-click to choose where)" : title
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let pressed = isHighlighted
        NSColor(white: pressed ? 0.82 : (hovering ? 1.0 : 0.93), alpha: 0.96).setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        let attr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor(white: 0.1, alpha: 1)]
        let s = NSAttributedString(string: label, attributes: attr)
        let sz = s.size()
        s.draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2))
    }
}

/// Small light circle with a dark glyph (corner buttons).
final class QARoundButton: NSButton {
    var symbol: String { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    init(symbol: String, tip: String) {
        self.symbol = symbol
        super.init(frame: .zero)
        isBordered = false
        title = ""
        toolTip = tip
        setButtonType(.momentaryPushIn)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        NSColor(white: isHighlighted ? 0.78 : (hovering ? 1 : 0.9), alpha: 0.95).setFill()
        NSBezierPath(ovalIn: r).fill()
        guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(.init(pointSize: 9.5, weight: .bold)) else { return }
        let tinted = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect); NSColor(white: 0.16, alpha: 1).set(); rect.fill(using: .sourceAtop); return true
        }
        let s = tinted.size
        tinted.draw(in: NSRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height))
    }
}

/// In-card feedback ("✓ Copied", "✓ Link copied", upload progress ring).
final class QAToastView: NSView {
    private let blur = NSVisualEffectView()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let ring = CAShapeLayer()
    private let track = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        blur.material = .hudWindow
        blur.blendingMode = .withinWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        addSubview(blur)
        icon.contentTintColor = .white
        addSubview(icon)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        addSubview(label)
        for l in [track, ring] {
            l.fillColor = nil
            l.lineWidth = 3
            l.lineCap = .round
            layer?.addSublayer(l)
        }
        track.strokeColor = NSColor.white.withAlphaComponent(0.25).cgColor
        ring.strokeColor = NSColor.white.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { isHidden ? nil : self }

    func configure(text: String, symbol: String?, progress: Double?) {
        blur.frame = bounds
        label.stringValue = text
        let iconSize: CGFloat = 22
        let center = NSPoint(x: bounds.midX, y: bounds.midY + 8)
        label.frame = NSRect(x: 4, y: center.y - iconSize / 2 - 22, width: bounds.width - 8, height: 16)
        if let symbol {
            icon.isHidden = false
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 18, weight: .bold))
            icon.frame = NSRect(x: center.x - iconSize / 2, y: center.y - iconSize / 2, width: iconSize, height: iconSize)
            ring.isHidden = true; track.isHidden = true
        } else {
            icon.isHidden = true
            ring.isHidden = false; track.isHidden = false
            let r = CGRect(x: center.x - 11, y: center.y - 11, width: 22, height: 22)
            let path = CGMutablePath()
            path.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: 11, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
            track.path = path; ring.path = path
            CATransaction.begin(); CATransaction.setDisableActions(true)
            ring.strokeEnd = CGFloat(max(0.02, min(1, progress ?? 0)))
            CATransaction.commit()
        }
    }
}
