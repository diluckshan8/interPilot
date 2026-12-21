import AppKit
import CoreGraphics
import CoreText
import Foundation

// Usage: swift scripts/generate_assets.swift <output-assets-dir>
let args = CommandLine.arguments
let assetsDir = URL(fileURLWithPath: args.count > 1 ? args[1] : "assets", isDirectory: true)
let iconsetDir = assetsDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)

let fm = FileManager.default
try? fm.removeItem(at: iconsetDir)
try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "AssetGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url)
}

func makeTextLine(_ text: String, font: NSFont, color: NSColor, kern: CGFloat = 0) -> CTLine {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
        .kern: kern
    ]
    return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
}

func drawText(_ text: String, at point: CGPoint, font: NSFont, color: NSColor, centered: Bool = true, kern: CGFloat = 0, in ctx: CGContext) {
    let line = makeTextLine(text, font: font, color: color, kern: kern)
    let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
    let drawX = centered ? point.x - bounds.width * 0.5 : point.x
    ctx.textPosition = CGPoint(x: drawX, y: point.y)
    CTLineDraw(line, ctx)
}

// MARK: - 1. Minimal Professional App Icon & Logo (`i>` geometric mark in graphite squircle)

func renderLogoMark(pixelSize: Int) -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let s = CGFloat(pixelSize)
    let rect = CGRect(x: 0, y: 0, width: s, height: s)

    // macOS HIG rounded squircle frame with quiet outer breathing room
    let inset = s * 0.085
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let cornerRadius = cardRect.width * 0.225
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Subtle grounded contact shadow (no neon glow)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.014),
        blur: s * 0.032,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
    )
    ctx.addPath(cardPath)
    ctx.setFillColor(CGColor(red: 0.04, green: 0.05, blue: 0.06, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Anodized matte graphite gradient (#14171D -> #0A0C10)
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.082, green: 0.094, blue: 0.118, alpha: 1.0),
        CGColor(red: 0.039, green: 0.047, blue: 0.059, alpha: 1.0)
    ] as CFArray
    let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: cardRect.midX, y: cardRect.maxY),
        end: CGPoint(x: cardRect.midX, y: cardRect.minY),
        options: []
    )

    // Very soft top specular wash (physical glass/aluminum feel)
    let washColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.045),
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.0)
    ] as CFArray
    let wash = CGGradient(colorsSpace: colorSpace, colors: washColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        wash,
        start: CGPoint(x: cardRect.midX, y: cardRect.maxY),
        end: CGPoint(x: cardRect.midX, y: cardRect.midY),
        options: []
    )

    // Crisp minimalist hairline bevel
    ctx.addPath(cardPath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.13))
    ctx.setLineWidth(max(1.0, s * 0.009))
    ctx.strokePath()

    // Geometric emblem: minimal `i` pill + circular node paired with directional pilot chevron `>`
    // Optical center horizontally balanced for crisp legibility from 16px to 1024px.
    let strokeW = s * 0.078
    let stemX = s * 0.315
    let stemBottom = s * 0.315
    let stemHeight = s * 0.245
    let dotDiameter = strokeW
    let dotY = stemBottom + stemHeight + s * 0.050

    let stemRect = CGRect(x: stemX, y: stemBottom, width: strokeW, height: stemHeight)
    let stemPath = CGPath(roundedRect: stemRect, cornerWidth: strokeW * 0.5, cornerHeight: strokeW * 0.5, transform: nil)
    let dotRect = CGRect(x: stemX, y: dotY, width: dotDiameter, height: dotDiameter)

    // Crisp off-white #F4F6F9 for `i`
    ctx.setFillColor(CGColor(red: 0.957, green: 0.965, blue: 0.976, alpha: 1.0))
    ctx.addPath(stemPath)
    ctx.fillPath()
    ctx.fillEllipse(in: dotRect)

    // Directional pilot chevron `>` in cool platinum #CBD5E1 (echoes forward guidance & audio flow)
    let chevPath = CGMutablePath()
    let chevLeftX = s * 0.505
    let chevTipX = s * 0.675
    let chevTopY = s * 0.642
    let chevMidY = s * 0.490
    let chevBotY = s * 0.338
    chevPath.move(to: CGPoint(x: chevLeftX, y: chevTopY))
    chevPath.addLine(to: CGPoint(x: chevTipX, y: chevMidY))
    chevPath.addLine(to: CGPoint(x: chevLeftX, y: chevBotY))

    ctx.addPath(chevPath)
    ctx.setStrokeColor(CGColor(red: 0.796, green: 0.835, blue: 0.882, alpha: 1.0))
    ctx.setLineWidth(strokeW)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    ctx.restoreGState()
    return ctx.makeImage()!
}

let iconSpecs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in iconSpecs {
    let img = renderLogoMark(pixelSize: px)
    try savePNG(img, to: iconsetDir.appendingPathComponent(filename))
}

let logo1024 = renderLogoMark(pixelSize: 1024)
let logoURL = assetsDir.appendingPathComponent("logo.png")
try savePNG(logo1024, to: logoURL)

let icnsURL = assetsDir.appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    fputs("ERROR: iconutil failed with status \(iconutil.terminationStatus)\n", stderr)
    exit(1)
}
print("[OK] Generated \(logoURL.path) and \(icnsURL.path)")

// MARK: - 2. Minimal Editorial README Cover Banner (1600x540)

func renderCoverBanner(logoImage: CGImage) -> CGImage {
    let w = 1600
    let h = 540
    let wf = CGFloat(w)
    let hf = CGFloat(h)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // Matte obsidian-slate background (#0C0E12 -> #11141B)
    let bgColors = [
        CGColor(red: 0.047, green: 0.055, blue: 0.071, alpha: 1.0),
        CGColor(red: 0.067, green: 0.078, blue: 0.106, alpha: 1.0)
    ] as CFArray
    let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: hf), end: CGPoint(x: wf, y: 0), options: [])

    // Ultra-subtle architectural grid
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.028))
    ctx.setLineWidth(1.0)
    for x in stride(from: CGFloat(80), to: wf, by: 80) {
        ctx.move(to: CGPoint(x: x, y: 0))
        ctx.addLine(to: CGPoint(x: x, y: hf))
    }
    for y in stride(from: CGFloat(60), to: hf, by: 60) {
        ctx.move(to: CGPoint(x: 0, y: y))
        ctx.addLine(to: CGPoint(x: wf, y: y))
    }
    ctx.strokePath()

    // Subtle hairline outer frame
    let frameRect = CGRect(x: 20, y: 20, width: wf - 40, height: hf - 40)
    let framePath = CGPath(roundedRect: frameRect, cornerWidth: 20, cornerHeight: 20, transform: nil)
    ctx.addPath(framePath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.09))
    ctx.setLineWidth(1.2)
    ctx.strokePath()

    // Left column: logo mark + wordmark + concise tagline + monochrome spec row
    let logoSize: CGFloat = 92
    let logoRect = CGRect(x: 78, y: 318, width: logoSize, height: logoSize)
    ctx.draw(logoImage, in: logoRect)

    drawText(
        "interPilot",
        at: CGPoint(x: 86, y: 224),
        font: NSFont.systemFont(ofSize: 64, weight: .bold),
        color: NSColor(calibratedRed: 0.96, green: 0.97, blue: 0.98, alpha: 1.0),
        centered: false,
        kern: -1.4,
        in: ctx
    )

    drawText(
        "Offline live technical interview assistant for macOS.",
        at: CGPoint(x: 88, y: 174),
        font: NSFont.systemFont(ofSize: 22, weight: .regular),
        color: NSColor(calibratedRed: 0.58, green: 0.64, blue: 0.72, alpha: 1.0),
        centered: false,
        in: ctx
    )

    drawText(
        "Apple Silicon · Metal  |  Core Audio Tap  |  Whisper + Qwen 2.5  |  100% Local",
        at: CGPoint(x: 88, y: 108),
        font: NSFont.monospacedSystemFont(ofSize: 13.5, weight: .medium),
        color: NSColor(calibratedRed: 0.43, green: 0.49, blue: 0.57, alpha: 1.0),
        centered: false,
        in: ctx
    )

    // Right column: minimal architectural HUD wireframe preview
    let hudRect = CGRect(x: 940, y: 88, width: 572, height: 364)
    let hudPath = CGPath(roundedRect: hudRect, cornerWidth: 16, cornerHeight: 16, transform: nil)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -10),
        blur: 28,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45)
    )
    ctx.addPath(hudPath)
    ctx.setFillColor(CGColor(red: 0.078, green: 0.094, blue: 0.125, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.addPath(hudPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.11))
    ctx.setLineWidth(1.2)
    ctx.strokePath()

    // Status pills row inside HUD preview
    func drawPill(x: CGFloat, y: CGFloat, label: String, width: CGFloat, dotColor: CGColor?) {
        let pRect = CGRect(x: x, y: y, width: width, height: 26)
        let pPath = CGPath(roundedRect: pRect, cornerWidth: 13, cornerHeight: 13, transform: nil)
        ctx.addPath(pPath)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.055))
        ctx.fillPath()
        ctx.addPath(pPath)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.09))
        ctx.setLineWidth(0.9)
        ctx.strokePath()

        var textX = x + 12
        if let dotColor {
            ctx.setFillColor(dotColor)
            ctx.fillEllipse(in: CGRect(x: x + 11, y: y + 9.5, width: 7, height: 7))
            textX = x + 24
        }
        drawText(
            label,
            at: CGPoint(x: textX, y: y + 8),
            font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            color: NSColor(white: 0.78, alpha: 1.0),
            centered: false,
            in: ctx
        )
    }

    drawPill(x: 966, y: 404, label: "Stealth ON", width: 108, dotColor: CGColor(red: 0.82, green: 0.86, blue: 0.91, alpha: 1.0))
    drawPill(x: 1084, y: 404, label: "Listening", width: 102, dotColor: CGColor(red: 0.44, green: 0.82, blue: 0.62, alpha: 1.0))
    drawPill(x: 1196, y: 404, label: "71 ms TTFT", width: 96, dotColor: nil)

    // Divider line
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.07))
    ctx.setLineWidth(1.0)
    ctx.move(to: CGPoint(x: 966, y: 386))
    ctx.addLine(to: CGPoint(x: 1486, y: 386))
    ctx.strokePath()

    // Question header inside preview
    drawText(
        "How do Kafka consumer groups rebalance partitions?",
        at: CGPoint(x: 966, y: 350),
        font: NSFont.systemFont(ofSize: 14.5, weight: .semibold),
        color: NSColor(white: 0.90, alpha: 1.0),
        centered: false,
        in: ctx
    )

    // Direct answer label + minimal clean wireframe text bars
    drawText(
        "DIRECT ANSWER",
        at: CGPoint(x: 966, y: 314),
        font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
        color: NSColor(calibratedRed: 0.56, green: 0.63, blue: 0.72, alpha: 1.0),
        centered: false,
        kern: 0.8,
        in: ctx
    )

    func drawBar(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, alpha: CGFloat) {
        let r = CGRect(x: x, y: y, width: width, height: height)
        let p = CGPath(roundedRect: r, cornerWidth: height * 0.5, cornerHeight: height * 0.5, transform: nil)
        ctx.addPath(p)
        ctx.setFillColor(CGColor(red: 0.80, green: 0.85, blue: 0.91, alpha: alpha))
        ctx.fillPath()
    }

    drawBar(x: 966, y: 290, width: 492, height: 10, alpha: 0.28)
    drawBar(x: 966, y: 270, width: 386, height: 10, alpha: 0.19)

    drawText(
        "KEY POINTS",
        at: CGPoint(x: 966, y: 234),
        font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
        color: NSColor(calibratedRed: 0.56, green: 0.63, blue: 0.72, alpha: 1.0),
        centered: false,
        kern: 0.8,
        in: ctx
    )

    let bulletYs: [(CGFloat, CGFloat)] = [(208, 430), (182, 466), (156, 392)]
    for (by, bw) in bulletYs {
        ctx.setFillColor(CGColor(red: 0.68, green: 0.74, blue: 0.82, alpha: 0.65))
        ctx.fillEllipse(in: CGRect(x: 968, y: by + 2, width: 5, height: 5))
        drawBar(x: 984, y: by, width: bw, height: 9, alpha: 0.18)
    }

    // Minimal transcript strip at bottom of HUD preview
    let stripRect = CGRect(x: 966, y: 112, width: 520, height: 28)
    let stripPath = CGPath(roundedRect: stripRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
    ctx.addPath(stripPath)
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.28))
    ctx.fillPath()
    drawText(
        "[YOU] filtered -> rolling memory   |   [INT] active prompt",
        at: CGPoint(x: 980, y: 121),
        font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
        color: NSColor(calibratedRed: 0.50, green: 0.56, blue: 0.64, alpha: 0.90),
        centered: false,
        in: ctx
    )

    return ctx.makeImage()!
}

let coverImage = renderCoverBanner(logoImage: logo1024)
let coverURL = assetsDir.appendingPathComponent("cover.png")
try savePNG(coverImage, to: coverURL)
print("[OK] Generated \(coverURL.path)")

// MARK: - 3. Matching Minimal DMG Installer Background (660x420 logical)

func renderDMGBackground(scale: Int) -> CGImage {
    let logicalW: CGFloat = 660
    let logicalH: CGFloat = 420
    let w = Int(logicalW) * scale
    let h = Int(logicalH) * scale
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let bgColors = [
        CGColor(red: 0.047, green: 0.055, blue: 0.071, alpha: 1.0),
        CGColor(red: 0.067, green: 0.078, blue: 0.106, alpha: 1.0)
    ] as CFArray
    let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: 0, y: logicalH),
        end: CGPoint(x: logicalW, y: 0),
        options: []
    )

    // Quiet architectural dot grid
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.032))
    for gx in stride(from: CGFloat(24), to: logicalW, by: 28) {
        for gy in stride(from: CGFloat(24), to: logicalH, by: 28) {
            ctx.fillEllipse(in: CGRect(x: gx - 0.7, y: gy - 0.7, width: 1.4, height: 1.4))
        }
    }

    drawText(
        "Install interPilot",
        at: CGPoint(x: logicalW * 0.5, y: 348),
        font: NSFont.systemFont(ofSize: 22, weight: .semibold),
        color: NSColor(white: 0.96, alpha: 1.0),
        kern: -0.4,
        in: ctx
    )
    drawText(
        "100% Offline · Apple Silicon · Native Swift & Metal",
        at: CGPoint(x: logicalW * 0.5, y: 326),
        font: NSFont.systemFont(ofSize: 11.2, weight: .medium),
        color: NSColor(calibratedRed: 0.58, green: 0.64, blue: 0.72, alpha: 0.90),
        in: ctx
    )

    // Hairline rounded drop zones aligned to Finder coordinates (180, 210) & (480, 210)
    let leftZone = CGRect(x: 116, y: 146, width: 128, height: 128)
    let rightZone = CGRect(x: 416, y: 146, width: 128, height: 128)
    for (idx, zone) in [leftZone, rightZone].enumerated() {
        let p = CGPath(roundedRect: zone, cornerWidth: 26, cornerHeight: 26, transform: nil)
        ctx.addPath(p)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.028))
        ctx.fillPath()
        ctx.addPath(p)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: idx == 1 ? 0.22 : 0.12))
        ctx.setLineWidth(1.1)
        if idx == 1 {
            ctx.setLineDash(phase: 0, lengths: [6, 5])
        } else {
            ctx.setLineDash(phase: 0, lengths: [])
        }
        ctx.strokePath()
    }
    ctx.setLineDash(phase: 0, lengths: [])

    // Monochrome platinum arrow
    let arrowY: CGFloat = 210
    ctx.setStrokeColor(CGColor(red: 0.80, green: 0.84, blue: 0.89, alpha: 0.82))
    ctx.setLineWidth(2.6)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: 276, y: arrowY))
    ctx.addLine(to: CGPoint(x: 382, y: arrowY))
    ctx.strokePath()

    ctx.move(to: CGPoint(x: 370, y: arrowY + 10))
    ctx.addLine(to: CGPoint(x: 384, y: arrowY))
    ctx.addLine(to: CGPoint(x: 370, y: arrowY - 10))
    ctx.strokePath()

    drawText(
        "Drag interPilot into Applications",
        at: CGPoint(x: logicalW * 0.5, y: 74),
        font: NSFont.systemFont(ofSize: 12.2, weight: .medium),
        color: NSColor(white: 0.78, alpha: 0.90),
        in: ctx
    )
    drawText(
        "Models bundled inside the app. No virtual audio driver required.",
        at: CGPoint(x: logicalW * 0.5, y: 52),
        font: NSFont.systemFont(ofSize: 10.2, weight: .regular),
        color: NSColor(white: 0.52, alpha: 0.85),
        in: ctx
    )

    return ctx.makeImage()!
}

let bg1x = renderDMGBackground(scale: 1)
let bg2x = renderDMGBackground(scale: 2)
let bg1xURL = assetsDir.appendingPathComponent("dmg_background.png")
let bg2xURL = assetsDir.appendingPathComponent("dmg_background@2x.png")
let bgTiffURL = assetsDir.appendingPathComponent("dmg_background.tiff")

try savePNG(bg1x, to: bg1xURL)
try savePNG(bg2x, to: bg2xURL)

let tiffutil = Process()
tiffutil.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
tiffutil.arguments = ["-cathidpicheck", bg1xURL.path, bg2xURL.path, "-out", bgTiffURL.path]
try tiffutil.run()
tiffutil.waitUntilExit()
guard tiffutil.terminationStatus == 0 else {
    fputs("ERROR: tiffutil failed with status \(tiffutil.terminationStatus)\n", stderr)
    exit(1)
}
print("[OK] Generated \(bg1xURL.path), \(bg2xURL.path), \(bgTiffURL.path)")
