import AppKit
import ScreenCaptureKit

/// Thin async wrapper around ScreenCaptureKit for still captures.
enum ScreenCapturer {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    static func openPermissionSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(u)
        }
    }

    static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    static func ownApp(in content: SCShareableContent) -> [SCRunningApplication] {
        let pid = ProcessInfo.processInfo.processIdentifier
        return content.applications.filter { $0.processID == pid }
    }

    /// Finder's desktop-icon layer (sits just above the wallpaper, below normal windows).
    static func isDesktopIcons(_ w: SCWindow) -> Bool {
        guard w.owningApplication?.bundleIdentifier == "com.apple.finder" else { return false }
        return w.windowLayer < 0 && w.windowLayer > Int(CGWindowLevelForKey(.desktopWindow))
    }

    static func display(_ id: CGDirectDisplayID, in content: SCShareableContent) -> SCDisplay? {
        content.displays.first { $0.displayID == id }
    }

    /// Capture a whole display (or a sub-rect in display-local, top-left-origin points). Excludes this app's windows
    /// unless `includeOwnWindows` is set.
    static func capture(displayID: CGDirectDisplayID, rect: CGRect? = nil, showCursor: Bool = false,
                        includeOwnWindows: Bool = false, excludingWindowIDs: [CGWindowID] = []) async throws -> CGImage {
        let content = try await content()
        guard let display = display(displayID, in: content) ?? content.displays.first else {
            throw NSError(domain: "Lenscap", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display"])
        }
        let filter: SCContentFilter
        if includeOwnWindows {
            let ex = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
            filter = SCContentFilter(display: display, excludingWindows: ex)
        } else {
            if Prefs.bool(PrefKey.hideIconsInScreenshots) {
                let pid = ProcessInfo.processInfo.processIdentifier
                let ex = content.windows.filter { $0.owningApplication?.processID == pid || isDesktopIcons($0) }
                filter = SCContentFilter(display: display, excludingWindows: ex)
            } else {
                filter = SCContentFilter(display: display, excludingApplications: ownApp(in: content), exceptingWindows: [])
            }
        }
        let scale = CGFloat(filter.pointPixelScale)
        let cfg = SCStreamConfiguration()
        cfg.showsCursor = showCursor
        cfg.captureResolution = .best
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.ignoreGlobalClipDisplay = false
        if let rect {
            let r = rect.intersection(CGRect(x: 0, y: 0, width: CGFloat(display.width), height: CGFloat(display.height)))
            cfg.sourceRect = r
            cfg.width = max(1, Int((r.width * scale).rounded()))
            cfg.height = max(1, Int((r.height * scale).rounded()))
        } else {
            cfg.width = Int(CGFloat(display.width) * scale)
            cfg.height = Int(CGFloat(display.height) * scale)
        }
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    /// Capture a single window independent of what covers it. Returns image + pixel scale.
    static func capture(windowID: CGWindowID, shadow: Bool, showCursor: Bool = false) async throws -> (CGImage, CGFloat) {
        let content = try await content()
        guard let w = content.windows.first(where: { $0.windowID == windowID }) else {
            throw NSError(domain: "Lenscap", code: 2, userInfo: [NSLocalizedDescriptionKey: "Window not found"])
        }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let scale = CGFloat(filter.pointPixelScale)
        let cfg = SCStreamConfiguration()
        cfg.showsCursor = showCursor
        cfg.captureResolution = .best
        cfg.ignoreShadowsSingleWindow = !shadow
        cfg.shouldBeOpaque = false
        cfg.colorSpaceName = CGColorSpace.sRGB
        let r = filter.contentRect
        cfg.width = Int(r.width * scale)
        cfg.height = Int(r.height * scale)
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        return (img, scale)
    }

    /// Ordinary app windows currently on screen, front-to-back, in CG global coordinates (top-left origin).
    struct WindowInfo { let id: CGWindowID; let frame: CGRect; let owner: String; let title: String; let pid: pid_t }

    static func onScreenWindows() -> [WindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        var out: [WindowInfo] = []
        for d in list {
            guard let layer = d[kCGWindowLayer as String] as? Int, layer == 0,
                  let id = d[kCGWindowNumber as String] as? CGWindowID,
                  let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let b = d[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let alpha = d[kCGWindowAlpha as String] as? CGFloat ?? 1
            if alpha < 0.05 { continue }
            let f = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if f.width < 40 || f.height < 40 { continue }
            out.append(WindowInfo(id: id, frame: f, owner: d[kCGWindowOwnerName as String] as? String ?? "",
                                  title: d[kCGWindowName as String] as? String ?? "", pid: pid))
        }
        return out
    }
}
