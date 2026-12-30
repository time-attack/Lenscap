import AppKit
import Vision

/// On-device OCR + QR/barcode reading.
@MainActor
enum TextRecognizer {
    /// Select an area on screen, recognise its text and copy it.
    static func captureText(keepLineBreaks: Bool? = nil) {
        var o = SelectionOptions()
        o.mode = .area
        o.hint = "Select an area to copy its text · Esc to cancel"
        SelectionOverlay.begin(o) { result in
            guard let result else { return }
            Task { @MainActor in
                guard let (img, _) = await result.captureStill() else { HUD.show("Capture failed", symbol: "exclamationmark.triangle"); return }
                recognize(img, keepLineBreaks: keepLineBreaks)
            }
        }
    }

    /// Recognise text (and QR codes) in `image`, copy the result and report it in a HUD.
    static func recognize(_ image: CGImage) { recognize(image, keepLineBreaks: nil) }

    static func recognize(_ image: CGImage, keepLineBreaks: Bool?) {
        Task { @MainActor in
            var (text, codes) = await Task.detached(priority: .userInitiated) { OCREngine.run(image) }.value
            let keep = keepLineBreaks ?? (UserDefaults.standard.object(forKey: PrefKey.ocrKeepLineBreaks) as? Bool ?? true)
            if !keep { text = text.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ") }
            if !codes.isEmpty {
                let payload = codes.joined(separator: "\n")
                Output.copyText(payload)
                if codes.count == 1, let url = URL(string: payload), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                    OCRLinkToast.show(url: url)
                } else {
                    HUD.show("QR code copied: \(snippet(payload))", symbol: "qrcode", duration: 2.5)
                }
                return
            }
            guard !text.isEmpty else { HUD.show("No text found", symbol: "text.magnifyingglass"); return }
            Output.copyText(text)
            if Prefs.bool(PrefKey.ocrDetectLinks), let link = links(in: text).first {
                OCRLinkToast.show(url: link)
                return
            }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: true).count
            HUD.show("Copied \(lines == 1 ? "text" : "\(lines) lines"): \(snippet(text))", symbol: "text.viewfinder", duration: 2.2)
        }
    }

    /// Web links / emails found in recognised text (Settings → Advanced → Detect links).
    static func links(in text: String) -> [URL] {
        guard let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        return det.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { $0.url }
    }

    private static func snippet(_ s: String) -> String {
        let one = s.replacingOccurrences(of: "\n", with: " ")
        return one.count > 42 ? String(one.prefix(40)) + "…" : one
    }
}

/// Pure Vision work (runs off the main thread).
enum OCREngine {
    static func run(_ image: CGImage) -> (text: String, codes: [String]) {
        // Upscale tiny crops: Vision is much more accurate with ≥ ~20 px tall glyphs.
        var img = image
        if image.height < 120, let up = ImageUtil.resize(image, scale: 3) { img = up }
        else if image.height < 300, let up = ImageUtil.resize(image, scale: 2) { img = up }

        let textReq = VNRecognizeTextRequest()
        textReq.recognitionLevel = .accurate
        textReq.usesLanguageCorrection = true
        let lang = UserDefaults.standard.string(forKey: PrefKey.ocrLanguage) ?? "auto"
        if lang == "auto" || lang.isEmpty { textReq.automaticallyDetectsLanguage = true }
        else { textReq.automaticallyDetectsLanguage = false; textReq.recognitionLanguages = [lang] }
        let codeReq = VNDetectBarcodesRequest()
        let handler = VNImageRequestHandler(cgImage: img, options: [:])
        try? handler.perform([codeReq, textReq])

        var seen = Set<String>()
        let codes = (codeReq.results ?? []).compactMap { $0.payloadStringValue }.filter { seen.insert($0).inserted }
        let obs = textReq.results ?? []
        // Line-break handling happens in TextRecognizer.recognize (pref or per-call override).
        return (layout(obs), codes)
    }

    /// Group observations into visual lines (top → bottom, left → right), keeping paragraph gaps.
    static func layout(_ obs: [VNRecognizedTextObservation]) -> String {
        struct Piece { let text: String; let box: CGRect }
        let pieces = obs.compactMap { o -> Piece? in
            guard let t = o.topCandidates(1).first?.string, !t.isEmpty else { return nil }
            return Piece(text: t, box: o.boundingBox)
        }.sorted { $0.box.midY > $1.box.midY }
        var lines: [[Piece]] = []
        for p in pieces {
            if let i = lines.indices.last, let ref = lines[i].first,
               abs(ref.box.midY - p.box.midY) < min(ref.box.height, p.box.height) * 0.5 {
                lines[i].append(p)
            } else { lines.append([p]) }
        }
        var out: [String] = []
        var prevBottom: CGFloat?
        var prevHeight: CGFloat = 0
        for line in lines {
            let sorted = line.sorted { $0.box.minX < $1.box.minX }
            let top = sorted.map { $0.box.maxY }.max() ?? 0
            let bottom = sorted.map { $0.box.minY }.min() ?? 0
            let h = top - bottom
            if let pb = prevBottom, pb - top > max(h, prevHeight) * 1.1 { out.append("") }   // paragraph break
            out.append(sorted.map(\.text).joined(separator: " "))
            prevBottom = bottom; prevHeight = h
        }
        return out.joined(separator: "\n")
    }
}

/// Small clickable toast offering to open a URL read from a QR code.
@MainActor
enum OCRLinkToast {
    private static var panel: NSPanel?
    private static var target: OCRLinkTarget?

    static func show(url: URL) {
        panel?.orderOut(nil)
        let icon = NSImageView(image: NSImage(systemSymbolName: "qrcode", accessibilityDescription: nil)!)
        icon.contentTintColor = .white
        let label = NSTextField(labelWithString: "QR link copied: \(url.absoluteString.count > 46 ? String(url.absoluteString.prefix(44)) + "…" : url.absoluteString)")
        label.textColor = .white
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        let t = OCRLinkTarget(url: url)
        target = t
        let open = NSButton(title: "Open", target: t, action: #selector(OCRLinkTarget.open))
        open.bezelStyle = .rounded
        let stack = NSStackView(views: [icon, label, open])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 10)
        let size = stack.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.level = .statusBar; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow; bg.state = .active; bg.appearance = NSAppearance(named: .vibrantDark)
        bg.wantsLayer = true; bg.layer?.cornerRadius = size.height / 2; bg.layer?.masksToBounds = true
        stack.frame = bg.bounds
        bg.addSubview(stack)
        p.contentView = bg
        let vf = NSScreen.underMouse.visibleFrame
        p.setFrameOrigin(NSPoint(x: vf.midX - size.width / 2, y: vf.minY + 80))
        p.orderFrontRegardless()
        panel = p
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if panel === p { dismiss() } }
    }

    static func dismiss() { panel?.orderOut(nil); panel = nil; target = nil }
}

final class OCRLinkTarget: NSObject {
    let url: URL
    init(url: URL) { self.url = url }
    @MainActor @objc func open() { NSWorkspace.shared.open(url); OCRLinkToast.dismiss() }
}
