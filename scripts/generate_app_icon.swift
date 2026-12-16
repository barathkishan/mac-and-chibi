#!/usr/bin/env swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - CLI Options

struct Options {
    var inputPath: String?
    var useFallback: Bool = false
    var outputICNSPath: String
    var outputPreviewPath: String
}

private func parseOptions(repoRoot: String) -> Options {
    var options = Options(
        inputPath: nil,
        useFallback: false,
        outputICNSPath: "\(repoRoot)/Resources/AppIcon.icns",
        outputPreviewPath: "\(repoRoot)/docs/art/app_icon.png"
    )

    var index = 1
    let args = CommandLine.arguments
    while index < args.count {
        switch args[index] {
        case "--input":
            if index + 1 < args.count {
                options.inputPath = args[index + 1]
                index += 1
            }
        case "--fallback":
            options.useFallback = true
        case "--output-icns":
            if index + 1 < args.count {
                options.outputICNSPath = args[index + 1]
                index += 1
            }
        case "--output-preview":
            if index + 1 < args.count {
                options.outputPreviewPath = args[index + 1]
                index += 1
            }
        case "--help", "-h":
            print("Usage: generate_app_icon [--input <image>] [--fallback] [--output-icns <path>] [--output-preview <path>]")
            exit(0)
        default:
            break
        }
        index += 1
    }
    return options
}

// MARK: - Image Helpers

private func loadCGImage(at path: String) -> CGImage? {
    let url = URL(fileURLWithPath: path)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
        return nil
    }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

private func savePNG(_ image: CGImage, to url: URL) -> Bool {
    try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        return false
    }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination)
}

private func makeContext(size: Int) -> CGContext? {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    return CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    )
}

// MARK: - macOS Squircle Geometry & Rendering

private func makeContinuousSquirclePath(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
    // CGPath(roundedRect:cornerWidth:cornerHeight:) approximates macOS icon tile geometry cleanly
    // and avoids sharp circular-arc tangent transitions via slight inset curves when rendered at 1024px.
    CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
}

private func tightCrop(_ image: CGImage) -> CGImage {
    let w = image.width
    let h = image.height
    guard w > 0, h > 0, let ctx = makeContext(size: max(w, h)) else { return image }
    let drawRect = CGRect(x: 0, y: 0, width: w, height: h)
    ctx.clear(CGRect(x: 0, y: 0, width: max(w, h), height: max(w, h)))
    ctx.draw(image, in: drawRect)
    guard let data = ctx.data else { return image }
    let stride = max(w, h) * 4
    let ptr = data.bindMemory(to: UInt8.self, capacity: max(w, h) * stride)
    var minX = w, maxX = -1, minY = h, maxY = -1
    for y in 0..<h {
        for x in 0..<w {
            let alpha = ptr[y * stride + x * 4 + 3]
            if alpha > 20 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
    }
    guard minX <= maxX, minY <= maxY else { return image }
    // Note: image coordinates for cropping use top-left origin
    let cropRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    return image.cropping(to: cropRect) ?? image
}

private func drawCloud(in ctx: CGContext, center: CGPoint, width: CGFloat, alpha: CGFloat) {
    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
    let h = width * 0.42
    ctx.fillEllipse(in: CGRect(x: center.x - width * 0.45, y: center.y - h * 0.45, width: width * 0.90, height: h * 0.72))
    ctx.fillEllipse(in: CGRect(x: center.x - width * 0.34, y: center.y - h * 0.10, width: width * 0.44, height: h * 0.75))
    ctx.fillEllipse(in: CGRect(x: center.x - width * 0.05, y: center.y - h * 0.04, width: width * 0.48, height: h * 0.82))
    ctx.fillEllipse(in: CGRect(x: center.x + width * 0.14, y: center.y - h * 0.30, width: width * 0.32, height: h * 0.56))
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

private func drawFallbackBackgroundAndCharacter(in ctx: CGContext, tileRect: CGRect, repoRoot: String) {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let gradientColors = [
        CGColor(red: 0.05, green: 0.36, blue: 0.82, alpha: 1.0), // Top zenith cerulean
        CGColor(red: 0.16, green: 0.62, blue: 0.95, alpha: 1.0), // Bright sky blue
        CGColor(red: 0.38, green: 0.82, blue: 0.98, alpha: 1.0), // Soft coastal sky
        CGColor(red: 0.99, green: 0.82, blue: 0.44, alpha: 1.0)  // Warm golden horizon
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: [0.0, 0.44, 0.78, 1.0]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
            end: CGPoint(x: tileRect.midX, y: tileRect.minY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    // Subtle Grand Line ocean wave band along bottom 20% of tile
    let seaTopY = tileRect.minY + tileRect.height * 0.21
    ctx.saveGState()
    let seaPath = CGMutablePath()
    seaPath.move(to: CGPoint(x: tileRect.minX, y: tileRect.minY))
    seaPath.addLine(to: CGPoint(x: tileRect.maxX, y: tileRect.minY))
    seaPath.addLine(to: CGPoint(x: tileRect.maxX, y: seaTopY))
    seaPath.addCurve(
        to: CGPoint(x: tileRect.minX, y: seaTopY + 12),
        control1: CGPoint(x: tileRect.midX + tileRect.width * 0.18, y: seaTopY + 26),
        control2: CGPoint(x: tileRect.midX - tileRect.width * 0.18, y: seaTopY - 14)
    )
    seaPath.closeSubpath()
    ctx.addPath(seaPath)
    ctx.clip()
    let seaColors = [
        CGColor(red: 0.04, green: 0.56, blue: 0.88, alpha: 1.0),
        CGColor(red: 0.03, green: 0.33, blue: 0.68, alpha: 1.0)
    ] as CFArray
    if let seaGrad = CGGradient(colorsSpace: colorSpace, colors: seaColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            seaGrad,
            start: CGPoint(x: tileRect.midX, y: seaTopY + 30),
            end: CGPoint(x: tileRect.midX, y: tileRect.minY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()

    // Warm sun halo behind Luffy
    let glowColors = [
        CGColor(red: 1.0, green: 0.96, blue: 0.70, alpha: 0.90),
        CGColor(red: 1.0, green: 0.84, blue: 0.36, alpha: 0.28),
        CGColor(red: 1.0, green: 0.78, blue: 0.24, alpha: 0.0)
    ] as CFArray
    if let radial = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 0.45, 1.0]) {
        let center = CGPoint(x: tileRect.midX, y: tileRect.midY + 38)
        ctx.drawRadialGradient(
            radial,
            startCenter: center,
            startRadius: 16,
            endCenter: center,
            endRadius: tileRect.width * 0.48,
            options: []
        )
    }

    // Soft distant stylized clouds framing the icon
    drawCloud(in: ctx, center: CGPoint(x: tileRect.minX + tileRect.width * 0.18, y: tileRect.maxY - tileRect.height * 0.20), width: 220, alpha: 0.36)
    drawCloud(in: ctx, center: CGPoint(x: tileRect.maxX - tileRect.width * 0.16, y: tileRect.maxY - tileRect.height * 0.26), width: 190, alpha: 0.32)

    let spriteCandidates = [
        "\(repoRoot)/Resources/Characters/luffy/sprites/idle_stand.png",
        "\(repoRoot)/Resources/Characters/luffy/sprites/rubber_stretch.png",
        "\(repoRoot)/Resources/Characters/luffy/sprites/catch_happy.png"
    ]
    for candidate in spriteCandidates {
        if let rawSprite = loadCGImage(at: candidate) {
            let sprite = tightCrop(rawSprite)
            let maxW = tileRect.width * 0.74
            let maxH = tileRect.height * 0.78
            let scale = min(maxW / CGFloat(sprite.width), maxH / CGFloat(sprite.height))
            let drawW = round(CGFloat(sprite.width) * scale)
            let drawH = round(CGFloat(sprite.height) * scale)
            let drawRect = CGRect(
                x: round(tileRect.midX - drawW * 0.5),
                y: round(tileRect.midY - drawH * 0.5 - 6),
                width: drawW,
                height: drawH
            )

            // Soft ground shadow under sandals
            ctx.saveGState()
            ctx.setFillColor(CGColor(red: 0.01, green: 0.10, blue: 0.26, alpha: 0.28))
            ctx.fillEllipse(in: CGRect(x: tileRect.midX - drawW * 0.34, y: drawRect.minY - 12, width: drawW * 0.68, height: 28))
            ctx.restoreGState()

            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -8),
                blur: 22,
                color: CGColor(red: 0.02, green: 0.12, blue: 0.30, alpha: 0.28)
            )
            ctx.interpolationQuality = .high
            ctx.draw(sprite, in: drawRect)
            ctx.restoreGState()
            break
        }
    }
}

private func drawAspectFill(_ image: CGImage, in ctx: CGContext, targetRect: CGRect) {
    let imgW = CGFloat(image.width)
    let imgH = CGFloat(image.height)
    guard imgW > 0, imgH > 0 else { return }

    let scale = max(targetRect.width / imgW, targetRect.height / imgH)
    let drawW = imgW * scale
    let drawH = imgH * scale
    let drawRect = CGRect(
        x: targetRect.midX - drawW * 0.5,
        y: targetRect.midY - drawH * 0.5,
        width: drawW,
        height: drawH
    )
    ctx.interpolationQuality = .high
    ctx.draw(image, in: drawRect)
}

private func renderMasterIcon(sourceImage: CGImage?, repoRoot: String) -> CGImage? {
    let canvasSize = 1024
    guard let ctx = makeContext(size: canvasSize) else { return nil }

    ctx.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

    // macOS Big Sur–Sequoia HIG standard tile: 824x824 centered inside 1024x1024 (~100px margin)
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let cornerRadius: CGFloat = 186.0
    let squirclePath = makeContinuousSquirclePath(in: tileRect, cornerRadius: cornerRadius)

    // 1. Ambient drop shadow beneath the clipped tile
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14),
        blur: 28,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.30)
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(CGColor(red: 0.10, green: 0.35, blue: 0.72, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clipped tile artwork
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    if let sourceImage {
        drawAspectFill(sourceImage, in: ctx, targetRect: tileRect)
    } else {
        drawFallbackBackgroundAndCharacter(in: ctx, tileRect: tileRect, repoRoot: repoRoot)
    }

    ctx.restoreGState()

    // 3. Subtle inner highlight rim along the squircle edge for Light/Dark Mode pop
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()
    ctx.addPath(squirclePath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.24))
    ctx.setLineWidth(5.0) // Half clipped outside -> 2.5px visible inside
    ctx.strokePath()
    ctx.restoreGState()

    return ctx.makeImage()
}

private func resize(_ image: CGImage, to pixelSize: Int) -> CGImage? {
    guard let ctx = makeContext(size: pixelSize) else { return nil }
    let rect = CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize)
    ctx.clear(rect)
    ctx.interpolationQuality = .high
    ctx.draw(image, in: rect)
    return ctx.makeImage()
}

// MARK: - Main

let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .path

let options = parseOptions(repoRoot: repoRoot)

var loadedSource: CGImage?
if !options.useFallback, let inputPath = options.inputPath {
    loadedSource = loadCGImage(at: inputPath)
    if loadedSource == nil {
        fputs("Warning: Failed to load input image at \(inputPath), falling back to composite mode.\n", stderr)
    }
}

guard let master1024 = renderMasterIcon(sourceImage: loadedSource, repoRoot: repoRoot) else {
    fputs("Error: Failed to render 1024x1024 master icon.\n", stderr)
    exit(1)
}

// Save 512x512 transparent squircle preview for README/docs
if let preview512 = resize(master1024, to: 512) {
    let previewURL = URL(fileURLWithPath: options.outputPreviewPath)
    if !savePNG(preview512, to: previewURL) {
        fputs("Error: Failed to write preview PNG at \(previewURL.path)\n", stderr)
        exit(1)
    }
}

// Build temporary AppIcon.iconset with all 10 macOS icon slots
let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("MacAndChibiIcon-\(UUID().uuidString)", isDirectory: true)
let iconsetURL = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)

defer {
    try? FileManager.default.removeItem(at: tempDir)
}

try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let iconSlots: [(filename: String, pixels: Int)] = [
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

for slot in iconSlots {
    guard let scaled = (slot.pixels == 1024 ? master1024 : resize(master1024, to: slot.pixels)) else {
        fputs("Error: Failed to scale icon to \(slot.pixels)px.\n", stderr)
        exit(1)
    }
    let slotURL = iconsetURL.appendingPathComponent(slot.filename)
    guard savePNG(scaled, to: slotURL) else {
        fputs("Error: Failed to save \(slot.filename)\n", stderr)
        exit(1)
    }
}

let outputICNSURL = URL(fileURLWithPath: options.outputICNSPath)
try? FileManager.default.createDirectory(
    at: outputICNSURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconsetURL.path, "-o", outputICNSURL.path]

try process.run()
process.waitUntilExit()

guard process.terminationStatus == 0 else {
    fputs("Error: iconutil failed with exit status \(process.terminationStatus)\n", stderr)
    exit(1)
}

print("Generated AppIcon.icns at \(outputICNSURL.path) and preview at \(options.outputPreviewPath)")
