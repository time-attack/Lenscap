import AppKit
// Draws Lenscap's original app icon: indigo-to-coral squircle, white viewfinder corners and a lens.
let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let inset: CGFloat = 100, s = CGFloat(size)
let body = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
let path = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: CGColor(gray: 0, alpha: 0.35))
ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState(); ctx.addPath(path); ctx.clip()
let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [
    CGColor(srgbRed: 0.27, green: 0.22, blue: 0.95, alpha: 1), CGColor(srgbRed: 0.62, green: 0.29, blue: 0.93, alpha: 1),
    CGColor(srgbRed: 1.0, green: 0.45, blue: 0.42, alpha: 1)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
ctx.restoreGState()
// viewfinder corners
ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95)); ctx.setLineWidth(46); ctx.setLineCap(.round); ctx.setLineJoin(.round)
let f = body.insetBy(dx: 150, dy: 150), L: CGFloat = 120
for (p, dx, dy) in [(CGPoint(x: f.minX, y: f.maxY), 1.0, -1.0), (CGPoint(x: f.maxX, y: f.maxY), -1.0, -1.0),
                    (CGPoint(x: f.minX, y: f.minY), 1.0, 1.0), (CGPoint(x: f.maxX, y: f.minY), -1.0, 1.0)] {
    ctx.move(to: CGPoint(x: p.x, y: p.y + dy * L)); ctx.addLine(to: p); ctx.addLine(to: CGPoint(x: p.x + dx * L, y: p.y))
}
ctx.strokePath()
// lens
let c = CGPoint(x: s / 2, y: s / 2)
ctx.setFillColor(CGColor(gray: 1, alpha: 0.95)); ctx.fillEllipse(in: CGRect(x: c.x - 120, y: c.y - 120, width: 240, height: 240))
ctx.setFillColor(CGColor(srgbRed: 0.33, green: 0.22, blue: 0.85, alpha: 1)); ctx.fillEllipse(in: CGRect(x: c.x - 70, y: c.y - 70, width: 140, height: 140))
ctx.setFillColor(CGColor(gray: 1, alpha: 0.9)); ctx.fillEllipse(in: CGRect(x: c.x + 8, y: c.y + 18, width: 34, height: 34))
let img = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
