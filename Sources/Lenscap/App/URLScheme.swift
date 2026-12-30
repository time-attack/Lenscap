import ServiceManagement
import AppKit
import ApplicationServices

/// `lenscap://<command>?<params>` automation API (Settings → Advanced → Allow URL scheme API).
///
/// Commands: all-in-one · capture-area (x, y, width, height, display, action) · capture-previous-area (action) ·
/// capture-fullscreen (action, display) · capture-window (action) · self-timer · scrolling-capture ·
/// capture-text (linebreaks) · record-screen (format=video|gif|studio) · open-annotate (filepath) · open-from-clipboard ·
/// pin (filepath) · toggle-desktop-icons · hide-desktop-icons · show-desktop-icons · add-quick-access-overlay (filepath) ·
/// open-history · restore-recently-closed · open-settings (tab).
/// `action` = copy | save | annotate | upload | pin. x/y are top-left-origin points on `display` (1-based).
@MainActor
enum URLSchemeAPI {
    static func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "lenscap" else { return }
        let command = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        var q: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { q[item.name.lowercased()] = item.value ?? "" }

        // Dev / QA helpers work even when the public API is disabled.
        switch command {
        case "debug-screenshot": debugScreenshot(out: q["out"]); return
        case "debug-status": debugStatus(out: q["out"]); return
        case "launch-at-login":
            let on = (q["enabled"] ?? "1") != "0"
            do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { HUD.show("Couldn't change login item: \(error.localizedDescription)", symbol: "exclamationmark.triangle") }
            return
        default: break
        }
        guard Prefs.bool(PrefKey.urlSchemeEnabled) else {
            HUD.show("URL scheme API is disabled in Settings", symbol: "link.badge.plus"); return
        }
        let after = q["action"].flatMap { AfterCapture(action: $0) }
        let screen = display(q["display"])

        switch command {
        case "all-in-one": CaptureController.allInOne()
        case "capture-area":
            if let x = num(q["x"]), let y = num(q["y"]), let w = num(q["width"]), let h = num(q["height"]), w > 0, h > 0 {
                let f = screen.frame
                let rect = CGRect(x: f.minX + x, y: f.maxY - y - h, width: w, height: h)
                CaptureController.captureRect(rect, after: after)
            } else {
                CaptureController.area(after: after)
            }
        case "capture-previous-area": CaptureController.previousArea(after: after)
        case "capture-fullscreen": CaptureController.fullscreen(screen: screen, after: after)
        case "capture-window": CaptureController.window(after: after)
        case "self-timer": CaptureController.timer()
        case "scrolling-capture": ScrollingCapture.shared.start()
        case "capture-text":
            let lb = q["linebreaks"].map { $0.lowercased() != "false" && $0 != "0" }
            TextRecognizer.captureText(keepLineBreaks: lb)
        case "record-screen":
            let f: RecordingFormat = q["format"]?.lowercased() == "gif" ? .gif : (q["format"]?.lowercased() == "studio" ? .studio : .video)
            CaptureController.record(f)
        case "open-annotate":
            if let p = q["filepath"], !p.isEmpty {
                let u = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
                if u.pathExtension.lowercased() == "lenscap" { Hub.openProject(u) }
                else if let img = NSImage(contentsOf: u) { Hub.annotate(img, u) }
                else { HUD.show("Couldn't open \(u.lastPathComponent)", symbol: "exclamationmark.triangle") }
            } else { CaptureController.openAnnotate() }
        case "open-from-clipboard": CaptureController.perform(.annotateClipboard)
        case "pin":
            if let p = q["filepath"], !p.isEmpty {
                if let img = NSImage(contentsOfFile: (p as NSString).expandingTildeInPath) { Hub.pin(img) }
                else { HUD.show("Couldn't open image", symbol: "exclamationmark.triangle") }
            } else { CaptureController.pinFile() }
        case "toggle-desktop-icons": CaptureController.setDesktopIcons(hidden: !DesktopIcons.shared.hidden)
        case "hide-desktop-icons": CaptureController.setDesktopIcons(hidden: true)
        case "show-desktop-icons": CaptureController.setDesktopIcons(hidden: false)
        case "add-quick-access-overlay":
            guard let p = q["filepath"], !p.isEmpty else { return }
            let u = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: u.path) else { HUD.show("File not found", symbol: "exclamationmark.triangle"); return }
            let ext = u.pathExtension.lowercased()
            let kind: CaptureKind = ["mp4", "mov", "m4v"].contains(ext) ? .video : (ext == "gif" ? .gif : .area)
            Hub.showQuickAccess(CapturedItem(url: u, kind: kind, savedToUserFolder: true))
        case "open-history": HistoryWindow.show()
        case "restore-recently-closed": QuickAccess.shared.restoreLast()
        case "open-settings": Hub.openSettings(q["tab"])
        default: HUD.show("Unknown command: \(command)", symbol: "questionmark.circle")
        }
    }

    private static func num(_ s: String?) -> CGFloat? { s.flatMap { Double($0) }.map { CGFloat($0) } }

    private static func display(_ s: String?) -> NSScreen {
        if let i = s.flatMap({ Int($0) }), i >= 1, i <= NSScreen.screens.count { return NSScreen.screens[i - 1] }
        return NSScreen.underMouse
    }

    // MARK: QA helpers

    private static func debugScreenshot(out: String?) {
        let path = out.map { ($0 as NSString).expandingTildeInPath } ?? NSTemporaryDirectory() + "lenscap-debug.png"
        guard let screen = NSScreen.main else { return }
        Task {
            do {
                let img = try await ScreenCapturer.capture(displayID: screen.displayID, includeOwnWindows: true)
                Output.write(img, to: URL(fileURLWithPath: path), format: "png")
            } catch {
                try? "error: \(error.localizedDescription)".write(toFile: path + ".error.txt", atomically: true, encoding: .utf8)
            }
        }
    }

    private static func debugStatus(out: String?) {
        let path = out.map { ($0 as NSString).expandingTildeInPath } ?? NSTemporaryDirectory() + "lenscap-status.json"
        let info: [String: Any] = [
            "screenRecordingPermission": ScreenCapturer.hasPermission,
            "accessibility": AXIsProcessTrusted(),
            "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
            "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0",
            "recording": RecordingController.shared.isRecording,
            "overlayActive": SelectionOverlay.isActive,
        ]
        if let d = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: URL(fileURLWithPath: path))
        }
    }
}
