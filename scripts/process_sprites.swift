#!/usr/bin/env swift

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Configuration & Mappings

enum VerticalAlignment: String {
    case bottom
    case top
    case center
}

struct QuadrantSpriteSpec {
    let id: String
    let col: Int // 0 = left, 1 = right
    let row: Int // 0 = top, 1 = bottom
    let alignment: VerticalAlignment
    let targetHeight: Int
}

struct SheetSpec {
    let name: String
    let sourcePath: String
    let quadrants: [QuadrantSpriteSpec]
}

struct RGBABuffer {
    let width: Int
    let height: Int
    var pixels: [UInt8] // 4 bytes per pixel, top-down scanline order

    func index(x: Int, y: Int) -> Int {
        (y * width + x) * 4
    }
}

struct CropBox {
    let minX: Int
    let minY: Int
    let maxX: Int
    let maxY: Int

    var width: Int { maxX - minX + 1 }
    var height: Int { maxY - minY + 1 }
}

private func resolveSourceDir(repoRoot: String) -> String {
    let args = CommandLine.arguments
    if let sourceFlagIndex = args.firstIndex(of: "--source"),
       sourceFlagIndex + 1 < args.count {
        return args[sourceFlagIndex + 1]
    }
    if let envDir = ProcessInfo.processInfo.environment["SPRITE_SOURCE_DIR"],
       !envDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return envDir
    }
    return "\(repoRoot)/scripts/raw_sheets"
}

private let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .path
private let sourceDir = resolveSourceDir(repoRoot: repoRoot)
private let spritesOutputDir = "\(repoRoot)/Resources/Characters/luffy/sprites"
private let iconOutputPath = "\(repoRoot)/Resources/Characters/luffy/straw_hat.png"
private let qaSheetOutputPath = "\(repoRoot)/scripts/sprite_qa_sheet_v5.png"

private let sheetSpecs: [SheetSpec] = [
    SheetSpec(
        name: "sheet1",
        sourcePath: "\(sourceDir)/luffy_chibi_2x2_sprites_1797370272903.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "idle_sit", col: 0, row: 0, alignment: .bottom, targetHeight: 176),
            QuadrantSpriteSpec(id: "walk_1", col: 1, row: 0, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "walk_2", col: 0, row: 1, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "nap", col: 1, row: 1, alignment: .bottom, targetHeight: 150),
        ]
    ),
    SheetSpec(
        name: "sheet2",
        sourcePath: "\(sourceDir)/luffy_chibi_2x2_spritesheet_v2_1797370321844.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "hang_tired", col: 0, row: 0, alignment: .top, targetHeight: 228),
            QuadrantSpriteSpec(id: "full_belly", col: 1, row: 0, alignment: .bottom, targetHeight: 176),
            QuadrantSpriteSpec(id: "gear2", col: 0, row: 1, alignment: .bottom, targetHeight: 176),
            QuadrantSpriteSpec(id: "hot_fan", col: 1, row: 1, alignment: .bottom, targetHeight: 220),
        ]
    ),
    SheetSpec(
        name: "sheet3",
        sourcePath: "\(sourceDir)/luffy_chibi_pixel_poses_1797370269476.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "perch_sit", col: 0, row: 0, alignment: .bottom, targetHeight: 198),
            QuadrantSpriteSpec(id: "catch_happy", col: 1, row: 0, alignment: .bottom, targetHeight: 198),
            QuadrantSpriteSpec(id: "gomu_grab", col: 0, row: 1, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "drag_dangle", col: 1, row: 1, alignment: .center, targetHeight: 204),
        ]
    ),
    SheetSpec(
        name: "sheet4",
        sourcePath: "\(sourceDir)/luffy_chibi_pixel_2x2_grid_1797370287944.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "peek_notch", col: 0, row: 0, alignment: .bottom, targetHeight: 148),
            QuadrantSpriteSpec(id: "shocked_loud", col: 1, row: 0, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "stretch_yawn", col: 0, row: 1, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "gear5_hype", col: 1, row: 1, alignment: .bottom, targetHeight: 220),
        ]
    ),
    SheetSpec(
        name: "anim_run_a",
        sourcePath: "\(sourceDir)/luffy_run_spritesheet_1797395622988.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "run_0", col: 0, row: 0, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "run_1", col: 1, row: 0, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "run_2", col: 0, row: 1, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "run_3", col: 1, row: 1, alignment: .bottom, targetHeight: 220),
        ]
    ),
    SheetSpec(
        name: "anim_run_b_walk",
        sourcePath: "\(sourceDir)/luffy_chibi_stride_v3_1797395681671.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "run_4", col: 0, row: 0, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "run_5", col: 1, row: 0, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "walk_a", col: 0, row: 1, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "walk_b", col: 1, row: 1, alignment: .bottom, targetHeight: 220),
        ]
    ),
    SheetSpec(
        name: "anim_idle_alive",
        sourcePath: "\(sourceDir)/luffy_chibi_idle_2x2_1797395610664.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "idle_stand", col: 0, row: 0, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "idle_blink", col: 1, row: 0, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "idle_hat_adjust", col: 0, row: 1, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "idle_shadow_punch", col: 1, row: 1, alignment: .bottom, targetHeight: 220),
        ]
    ),
    SheetSpec(
        name: "anim_notch_upsidedown",
        sourcePath: "\(sourceDir)/luffy_upside_down_spritesheet_1797395612039.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "notch_down_0", col: 0, row: 0, alignment: .top, targetHeight: 220),
            QuadrantSpriteSpec(id: "notch_down_1", col: 1, row: 0, alignment: .top, targetHeight: 220),
            QuadrantSpriteSpec(id: "notch_down_2", col: 0, row: 1, alignment: .top, targetHeight: 220),
            QuadrantSpriteSpec(id: "notch_down_3", col: 1, row: 1, alignment: .top, targetHeight: 220),
        ]
    ),
    SheetSpec(
        name: "anim_throw_jump",
        sourcePath: "\(sourceDir)/luffy_physics_poses_sheet_v2_1797395640789.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "jump_crouch", col: 0, row: 0, alignment: .bottom, targetHeight: 176),
            QuadrantSpriteSpec(id: "jump_up", col: 1, row: 0, alignment: .center, targetHeight: 198),
            QuadrantSpriteSpec(id: "air_tumble", col: 0, row: 1, alignment: .center, targetHeight: 150),
            QuadrantSpriteSpec(id: "wall_bonk", col: 1, row: 1, alignment: .center, targetHeight: 198),
        ]
    ),
    SheetSpec(
        name: "anim_phone_tease",
        sourcePath: "\(sourceDir)/luffy_chibi_2x2_sprites_sheet_1797395618820.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "phone_look_up", col: 0, row: 0, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "phone_leap_catch", col: 1, row: 0, alignment: .center, targetHeight: 198),
            QuadrantSpriteSpec(id: "phone_victory", col: 0, row: 1, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "tease_windup", col: 1, row: 1, alignment: .bottom, targetHeight: 220),
        ]
    ),
    SheetSpec(
        name: "anim_stroll_v3",
        sourcePath: "\(sourceDir)/luffy_walk_2x2_1797413140154.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "stroll_0", col: 0, row: 0, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "stroll_1", col: 1, row: 0, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "stroll_2", col: 0, row: 1, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "stroll_3", col: 1, row: 1, alignment: .bottom, targetHeight: 220),
        ]
    ),
    SheetSpec(
        name: "anim_notch_head_v3",
        sourcePath: "\(sourceDir)/luffy_notch_upside_down_2x2_1797413161902.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "notch_head_0", col: 0, row: 0, alignment: .top, targetHeight: 126),
            QuadrantSpriteSpec(id: "notch_head_1", col: 1, row: 0, alignment: .top, targetHeight: 126),
            QuadrantSpriteSpec(id: "notch_head_2", col: 0, row: 1, alignment: .top, targetHeight: 126),
            QuadrantSpriteSpec(id: "notch_head_3", col: 1, row: 1, alignment: .top, targetHeight: 126),
        ]
    ),
    SheetSpec(
        name: "anim_extra_v3",
        sourcePath: "\(sourceDir)/luffy_sprites_extra_1797413143123.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "search_hang_0", col: 0, row: 0, alignment: .center, targetHeight: 198),
            QuadrantSpriteSpec(id: "search_hang_1", col: 1, row: 0, alignment: .center, targetHeight: 198),
            QuadrantSpriteSpec(id: "fall_straight", col: 0, row: 1, alignment: .center, targetHeight: 220),
            QuadrantSpriteSpec(id: "drop_ready", col: 1, row: 1, alignment: .bottom, targetHeight: 198),
        ]
    ),
    SheetSpec(
        name: "anim_parkour_v4",
        sourcePath: "\(sourceDir)/luffy_parkour_v4_1797420531712.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "monkey_hang_0", col: 0, row: 0, alignment: .top, targetHeight: 224),
            QuadrantSpriteSpec(id: "monkey_hang_1", col: 1, row: 0, alignment: .top, targetHeight: 224),
            QuadrantSpriteSpec(id: "wall_cling", col: 0, row: 1, alignment: .center, targetHeight: 204),
            QuadrantSpriteSpec(id: "rubber_stretch", col: 1, row: 1, alignment: .bottom, targetHeight: 220),
        ]
    ),
    SheetSpec(
        name: "anim_wall_climb_v5",
        sourcePath: "\(sourceDir)/luffy_wall_climb_v5_1797421486997.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "wall_climb_0", col: 0, row: 0, alignment: .center, targetHeight: 210),
            QuadrantSpriteSpec(id: "wall_climb_1", col: 1, row: 0, alignment: .center, targetHeight: 210),
            QuadrantSpriteSpec(id: "rubber_punch_air", col: 0, row: 1, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "somersault_joy", col: 1, row: 1, alignment: .center, targetHeight: 196),
        ]
    ),
    SheetSpec(
        name: "anim_climb_v2",
        sourcePath: "\(sourceDir)/luffy_wall_climb_sheet_v3_1797505664424.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "climb_reach_left", col: 0, row: 0, alignment: .center, targetHeight: 218),
            QuadrantSpriteSpec(id: "climb_pull_left", col: 1, row: 0, alignment: .center, targetHeight: 210),
            QuadrantSpriteSpec(id: "climb_reach_right", col: 0, row: 1, alignment: .center, targetHeight: 214),
            QuadrantSpriteSpec(id: "climb_pull_right", col: 1, row: 1, alignment: .center, targetHeight: 210),
        ]
    ),
    SheetSpec(
        name: "anim_movement_v2",
        sourcePath: "\(sourceDir)/luffy_2x2_movement_sprites_1797505548463.jpg",
        quadrants: [
            QuadrantSpriteSpec(id: "wall_slide_down", col: 0, row: 0, alignment: .center, targetHeight: 210),
            QuadrantSpriteSpec(id: "wall_ledge_vault", col: 1, row: 0, alignment: .bottom, targetHeight: 192),
            QuadrantSpriteSpec(id: "wind_brace", col: 0, row: 1, alignment: .bottom, targetHeight: 220),
            QuadrantSpriteSpec(id: "recover_breath", col: 1, row: 1, alignment: .bottom, targetHeight: 194),
        ]
    ),
]

private let iconSourcePath = "\(sourceDir)/luffy_straw_hat_pixel_icon_1797370267535.jpg"

// MARK: - CoreGraphics I/O Helpers

private let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
private let rgbaPremulBitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

func loadImageIntoRGBABuffer(path: String) throws -> RGBABuffer {
    let url = URL(fileURLWithPath: path)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw NSError(domain: "SpriteProcessor", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Failed to load image at \(path)"
        ])
    }

    let width = cgImage.width
    let height = cgImage.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)

    guard let ctx = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: srgbColorSpace,
        bitmapInfo: rgbaPremulBitmapInfo
    ) else {
        throw NSError(domain: "SpriteProcessor", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Failed to create CGContext for \(path)"
        ])
    }

    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    return RGBABuffer(width: width, height: height, pixels: pixels)
}

func makeCGImage(from buffer: RGBABuffer) throws -> CGImage {
    let data = Data(buffer.pixels)
    guard let provider = CGDataProvider(data: data as CFData),
          let image = CGImage(
              width: buffer.width,
              height: buffer.height,
              bitsPerComponent: 8,
              bitsPerPixel: 32,
              bytesPerRow: buffer.width * 4,
              space: srgbColorSpace,
              bitmapInfo: CGBitmapInfo(rawValue: rgbaPremulBitmapInfo),
              provider: provider,
              decode: nil,
              shouldInterpolate: true,
              intent: .defaultIntent
          ) else {
        throw NSError(domain: "SpriteProcessor", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "Failed to create CGImage from RGBA buffer"
        ])
    }
    return image
}

func writePNG(_ image: CGImage, to path: String) throws {
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw NSError(domain: "SpriteProcessor", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "Failed to create PNG destination at \(path)"
        ])
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "SpriteProcessor", code: 5, userInfo: [
            NSLocalizedDescriptionKey: "Failed to finalize PNG at \(path)"
        ])
    }
}

// MARK: - Chroma Keying, Island Removal, Edge Feather & Despill

func isBorderFloodChroma(r: Int, g: Int, b: Int) -> Bool {
    let maxRB = max(r, b)
    let excess = g - maxRB
    let ratio = Double(g) / Double(max(1, maxRB))
    // Primary bright chroma green + slightly shadowed green inside narrow crevices (e.g., arm/hat gaps).
    if g > 95 && ratio > 1.28 && excess > 35 { return true }
    if g > 55 && ratio > 1.60 && excess > 25 { return true }
    return false
}

func isStrongEnclosedChromaSeed(r: Int, g: Int, b: Int) -> Bool {
    let maxRB = max(r, b)
    return g > 110 && (g - maxRB) > 45 && Double(g) > Double(maxRB) * 1.35
}

func verifyCenterDividerIsClean(sheet: RGBABuffer, sheetName: String, inset: Int) {
    let halfW = sheet.width / 2
    let halfH = sheet.height / 2
    for y in 0..<sheet.height {
        for x in (halfW - inset)..<(halfW + inset) {
            let idx = sheet.index(x: x, y: y)
            let r = Int(sheet.pixels[idx]), g = Int(sheet.pixels[idx + 1]), b = Int(sheet.pixels[idx + 2])
            if !isBorderFloodChroma(r: r, g: g, b: b) {
                print("WARNING [\(sheetName)]: non-chroma pixel on vertical divider at (\(x),\(y)) rgb=(\(r),\(g),\(b))")
            }
        }
    }
    for y in (halfH - inset)..<(halfH + inset) {
        for x in 0..<sheet.width {
            let idx = sheet.index(x: x, y: y)
            let r = Int(sheet.pixels[idx]), g = Int(sheet.pixels[idx + 1]), b = Int(sheet.pixels[idx + 2])
            if !isBorderFloodChroma(r: r, g: g, b: b) {
                print("WARNING [\(sheetName)]: non-chroma pixel on horizontal divider at (\(x),\(y)) rgb=(\(r),\(g),\(b))")
            }
        }
    }
}

func extractSubBuffer(from source: RGBABuffer, x0: Int, y0: Int, width: Int, height: Int) -> RGBABuffer {
    var out = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        let srcOffset = source.index(x: x0, y: y0 + y)
        let dstOffset = y * width * 4
        out.replaceSubrange(dstOffset..<(dstOffset + width * 4), with: source.pixels[srcOffset..<(srcOffset + width * 4)])
    }
    return RGBABuffer(width: width, height: height, pixels: out)
}

func removeChromaBackgroundAndDespill(_ buffer: inout RGBABuffer) {
    let w = buffer.width
    let h = buffer.height
    let total = w * h

    var cleared = [Bool](repeating: false, count: total)
    var queue = [Int]()
    queue.reserveCapacity(total / 2)

    func rgbAt(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * w + x) * 4
        return (Int(buffer.pixels[i]), Int(buffer.pixels[i + 1]), Int(buffer.pixels[i + 2]))
    }

    // 1. Seed 4-connected BFS from all 4 outer edges.
    for x in 0..<w {
        for y in [0, h - 1] {
            let p = y * w + x
            if !cleared[p] {
                let (r, g, b) = rgbAt(x, y)
                if isBorderFloodChroma(r: r, g: g, b: b) {
                    cleared[p] = true
                    queue.append(p)
                }
            }
        }
    }
    for y in 0..<h {
        for x in [0, w - 1] {
            let p = y * w + x
            if !cleared[p] {
                let (r, g, b) = rgbAt(x, y)
                if isBorderFloodChroma(r: r, g: g, b: b) {
                    cleared[p] = true
                    queue.append(p)
                }
            }
        }
    }

    let dx4 = [-1, 1, 0, 0]
    let dy4 = [0, 0, -1, 1]
    var head = 0
    while head < queue.count {
        let cur = queue[head]
        head += 1
        let cx = cur % w
        let cy = cur / w
        for k in 0..<4 {
            let nx = cx + dx4[k]
            let ny = cy + dy4[k]
            if nx >= 0, nx < w, ny >= 0, ny < h {
                let n = ny * w + nx
                if !cleared[n] {
                    let (r, g, b) = rgbAt(nx, ny)
                    if isBorderFloodChroma(r: r, g: g, b: b) {
                        cleared[n] = true
                        queue.append(n)
                    }
                }
            }
        }
    }

    // 2. Clear enclosed chroma-green background pockets (between legs, under arms, hair curls).
    for y in 0..<h {
        for x in 0..<w {
            let p = y * w + x
            if !cleared[p] {
                let (r, g, b) = rgbAt(x, y)
                if isStrongEnclosedChromaSeed(r: r, g: g, b: b) {
                    cleared[p] = true
                    var islandQ = [p]
                    var iHead = 0
                    while iHead < islandQ.count {
                        let cur = islandQ[iHead]
                        iHead += 1
                        let cx = cur % w
                        let cy = cur / w
                        for k in 0..<4 {
                            let nx = cx + dx4[k]
                            let ny = cy + dy4[k]
                            if nx >= 0, nx < w, ny >= 0, ny < h {
                                let n = ny * w + nx
                                if !cleared[n] {
                                    let (nr, ng, nb) = rgbAt(nx, ny)
                                    if isBorderFloodChroma(r: nr, g: ng, b: nb) {
                                        cleared[n] = true
                                        islandQ.append(n)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // 3. Build 3px boundary distance ring around cleared pixels.
    var dist = [UInt8](repeating: 255, count: total)
    for p in 0..<total where cleared[p] {
        dist[p] = 0
    }
    for ring: UInt8 in 1...3 {
        let prevRing = ring - 1
        for y in 0..<h {
            for x in 0..<w {
                let p = y * w + x
                if dist[p] < ring { continue }
                var touchesPrev = false
                for dy in -1...1 where !touchesPrev {
                    for dx in -1...1 {
                        if dx == 0 && dy == 0 { continue }
                        let nx = x + dx, ny = y + dy
                        if nx >= 0, nx < w, ny >= 0, ny < h, dist[ny * w + nx] == prevRing {
                            touchesPrev = true
                            break
                        }
                    }
                }
                if touchesPrev {
                    dist[p] = ring
                }
            }
        }
    }

    // 4. Apply transparency, 1px edge alpha feathering, 3px green-channel despill, and premultiply.
    for p in 0..<total {
        let i = p * 4
        if dist[p] == 0 {
            buffer.pixels[i] = 0
            buffer.pixels[i + 1] = 0
            buffer.pixels[i + 2] = 0
            buffer.pixels[i + 3] = 0
            continue
        }

        let r = Int(buffer.pixels[i])
        var g = Int(buffer.pixels[i + 1])
        let b = Int(buffer.pixels[i + 2])
        var a = 255

        if dist[p] <= 3 {
            let maxRB = max(r, b)
            let excess = g - maxRB

            // Despill green spill on 1-3px edge halo.
            if g > maxRB {
                g = maxRB
            }

            // 1px edge alpha feather on pixels carrying anti-aliased green bleed.
            if dist[p] == 1 && excess > 6 {
                let spillFraction = min(0.85, Double(excess) / 70.0)
                a = max(32, Int(round((1.0 - spillFraction) * 255.0)))
            }
        }

        // Convert to premultiplied sRGB RGBA for clean CoreGraphics compositing/scaling.
        buffer.pixels[i] = UInt8((r * a + 127) / 255)
        buffer.pixels[i + 1] = UInt8((g * a + 127) / 255)
        buffer.pixels[i + 2] = UInt8((b * a + 127) / 255)
        buffer.pixels[i + 3] = UInt8(a)
    }
}

func tightBoundingBox(of buffer: RGBABuffer, alphaThreshold: UInt8 = 16) -> CropBox? {
    var minX = buffer.width
    var minY = buffer.height
    var maxX = -1
    var maxY = -1

    for y in 0..<buffer.height {
        for x in 0..<buffer.width {
            let a = buffer.pixels[buffer.index(x: x, y: y) + 3]
            if a > alphaThreshold {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
    }

    guard maxX >= minX, maxY >= minY else { return nil }
    return CropBox(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
}

func renderAlignedCanvas(
    croppedImage: CGImage,
    canvasSize: Int,
    maxContentWidth: Int,
    maxContentHeight: Int,
    alignment: VerticalAlignment,
    interpolation: CGInterpolationQuality
) throws -> CGImage {
    let cropW = Double(croppedImage.width)
    let cropH = Double(croppedImage.height)
    let scale = min(Double(maxContentWidth) / cropW, Double(maxContentHeight) / cropH)

    let scaledW = min(Double(maxContentWidth), round(cropW * scale))
    let scaledH = min(Double(maxContentHeight), round(cropH * scale))
    let drawX = round((Double(canvasSize) - scaledW) * 0.5)
    let drawY: Double
    switch alignment {
    case .bottom:
        drawY = 0.0
    case .top:
        drawY = Double(canvasSize) - scaledH
    case .center:
        drawY = round((Double(canvasSize) - scaledH) * 0.5)
    }

    var outPixels = [UInt8](repeating: 0, count: canvasSize * canvasSize * 4)
    guard let ctx = CGContext(
        data: &outPixels,
        width: canvasSize,
        height: canvasSize,
        bitsPerComponent: 8,
        bytesPerRow: canvasSize * 4,
        space: srgbColorSpace,
        bitmapInfo: rgbaPremulBitmapInfo
    ) else {
        throw NSError(domain: "SpriteProcessor", code: 6, userInfo: [
            NSLocalizedDescriptionKey: "Failed to create output canvas CGContext"
        ])
    }

    ctx.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
    ctx.interpolationQuality = interpolation
    ctx.setShouldAntialias(interpolation != .none)
    ctx.draw(croppedImage, in: CGRect(x: drawX, y: drawY, width: scaledW, height: scaledH))

    // Final post-scale despill on semi-transparent edge pixels to eliminate any resampling ringing tint.
    for i in stride(from: 0, to: outPixels.count, by: 4) {
        let a = outPixels[i + 3]
        if a > 0 && a < 252 {
            let maxRB = max(outPixels[i], outPixels[i + 2])
            if outPixels[i + 1] > maxRB {
                outPixels[i + 1] = maxRB
            }
        }
    }

    guard let finalImage = ctx.makeImage() else {
        throw NSError(domain: "SpriteProcessor", code: 7, userInfo: [
            NSLocalizedDescriptionKey: "Failed to make output CGImage"
        ])
    }
    return finalImage
}

// MARK: - QA Contact Sheet

func drawCheckerboard(
    in ctx: CGContext,
    rect: CGRect,
    squareSize: CGFloat,
    darkPalette: Bool
) {
    let c1: CGColor
    let c2: CGColor
    if darkPalette {
        c1 = CGColor(srgbRed: 0.14, green: 0.15, blue: 0.17, alpha: 1.0)
        c2 = CGColor(srgbRed: 0.22, green: 0.24, blue: 0.27, alpha: 1.0)
    } else {
        c1 = CGColor(srgbRed: 0.86, green: 0.87, blue: 0.89, alpha: 1.0)
        c2 = CGColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
    }

    ctx.saveGState()
    ctx.clip(to: rect)
    let cols = Int(ceil(rect.width / squareSize))
    let rows = Int(ceil(rect.height / squareSize))
    for row in 0..<rows {
        for col in 0..<cols {
            ctx.setFillColor(((row + col) % 2 == 0) ? c1 : c2)
            ctx.fill(CGRect(
                x: rect.minX + CGFloat(col) * squareSize,
                y: rect.minY + CGFloat(row) * squareSize,
                width: squareSize,
                height: squareSize
            ))
        }
    }
    ctx.restoreGState()
}

func drawLabel(_ text: String, in ctx: CGContext, x: CGFloat, y: CGFloat) {
    let font = CTFontCreateWithName("Menlo-Bold" as CFString, 12.0, nil)
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
            srgbRed: 0.94,
            green: 0.95,
            blue: 0.97,
            alpha: 1.0
        ),
    ]
    let attrString = NSAttributedString(string: text, attributes: attrs)
    let line = CTLineCreateWithAttributedString(attrString)
    ctx.saveGState()
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func generateQAContactSheet(
    items: [(label: String, image: CGImage)],
    outputPath: String
) throws {
    let cols = 6
    let rows = max(1, (items.count + cols - 1) / cols)
    let cellW = 280
    let cellH = 256
    let canvasW = cols * cellW
    let canvasH = rows * cellH

    var pixels = [UInt8](repeating: 0, count: canvasW * canvasH * 4)
    guard let ctx = CGContext(
        data: &pixels,
        width: canvasW,
        height: canvasH,
        bitsPerComponent: 8,
        bytesPerRow: canvasW * 4,
        space: srgbColorSpace,
        bitmapInfo: rgbaPremulBitmapInfo
    ) else {
        throw NSError(domain: "SpriteProcessor", code: 8, userInfo: [
            NSLocalizedDescriptionKey: "Failed to create QA sheet context"
        ])
    }

    ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

    for (index, item) in items.enumerated() where index < cols * rows {
        let col = index % cols
        let rowFromTop = index / cols
        // CGContext y=0 is bottom
        let cellX = CGFloat(col * cellW)
        let cellY = CGFloat(canvasH - (rowFromTop + 1) * cellH)
        let cellRect = CGRect(x: cellX, y: cellY, width: CGFloat(cellW), height: CGFloat(cellH))

        // Header bar (24px at top of cell)
        let headerH: CGFloat = 24
        let previewArea = CGRect(x: cellX, y: cellY, width: CGFloat(cellW), height: CGFloat(cellH) - headerH)
        let halfW = previewArea.width * 0.5

        drawCheckerboard(
            in: ctx,
            rect: CGRect(x: previewArea.minX, y: previewArea.minY, width: halfW, height: previewArea.height),
            squareSize: 10,
            darkPalette: true
        )
        drawCheckerboard(
            in: ctx,
            rect: CGRect(x: previewArea.minX + halfW, y: previewArea.minY, width: halfW, height: previewArea.height),
            squareSize: 10,
            darkPalette: false
        )

        // Header label bar
        ctx.setFillColor(CGColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1.0))
        ctx.fill(CGRect(x: cellX, y: cellY + previewArea.height, width: CGFloat(cellW), height: headerH))
        drawLabel(item.label, in: ctx, x: cellX + 8, y: cellY + previewArea.height + 6)

        // Draw sprite frame guide & sprite centered in preview area
        let frameSize: CGFloat = item.image.width <= 64 ? 192 : 224
        let drawX = round(previewArea.midX - frameSize * 0.5)
        let drawY = round(previewArea.midY - frameSize * 0.5)
        let spriteRect = CGRect(x: drawX, y: drawY, width: frameSize, height: frameSize)

        ctx.saveGState()
        ctx.interpolationQuality = item.image.width <= 64 ? .none : .high
        ctx.draw(item.image, in: spriteRect)
        ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 0.45, blue: 0.25, alpha: 0.45))
        ctx.setLineWidth(1.0)
        ctx.stroke(spriteRect.insetBy(dx: 0.5, dy: 0.5))
        ctx.restoreGState()

        // Cell border
        ctx.setStrokeColor(CGColor(srgbRed: 0.25, green: 0.27, blue: 0.32, alpha: 1.0))
        ctx.setLineWidth(1.0)
        ctx.stroke(cellRect.insetBy(dx: 0.5, dy: 0.5))
    }

    guard let qaImage = ctx.makeImage() else {
        throw NSError(domain: "SpriteProcessor", code: 9, userInfo: [
            NSLocalizedDescriptionKey: "Failed to make QA sheet CGImage"
        ])
    }
    try writePNG(qaImage, to: outputPath)
}

// MARK: - Main Execution

func run() throws {
    guard FileManager.default.fileExists(atPath: sourceDir) else {
        throw NSError(domain: "SpriteProcessor", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Source sprite directory not found at '\(sourceDir)'. Usage: swift scripts/process_sprites.swift --source /path/to/raw_sheets"
        ])
    }
    let inset = 4
    var qaItems: [(label: String, image: CGImage)] = []
    var writtenFiles: [(path: String, width: Int, height: Int, info: String)] = []

    let lock = NSLock()
    var firstError: Error?
    var indexedQA: [Int: (label: String, image: CGImage)] = [:]
    var indexedFiles: [Int: (path: String, width: Int, height: Int, info: String)] = [:]

    struct Job {
        let index: Int
        let sheetName: String
        let sheetBuf: RGBABuffer
        let quadrant: QuadrantSpriteSpec
    }

    var jobs: [Job] = []
    var nextIndex = 0
    for sheetSpec in sheetSpecs {
        let sheetBuf = try loadImageIntoRGBABuffer(path: sheetSpec.sourcePath)
        verifyCenterDividerIsClean(sheet: sheetBuf, sheetName: sheetSpec.name, inset: inset)
        for q in sheetSpec.quadrants {
            jobs.append(Job(index: nextIndex, sheetName: sheetSpec.name, sheetBuf: sheetBuf, quadrant: q))
            nextIndex += 1
        }
    }

    DispatchQueue.concurrentPerform(iterations: jobs.count) { idx in
        let job = jobs[idx]
        do {
            let sheetBuf = job.sheetBuf
            let q = job.quadrant
            let halfW = sheetBuf.width / 2
            let halfH = sheetBuf.height / 2

            let x0 = q.col == 0 ? 0 : halfW + inset
            let x1 = q.col == 0 ? halfW - inset : sheetBuf.width
            let y0 = q.row == 0 ? 0 : halfH + inset
            let y1 = q.row == 0 ? halfH - inset : sheetBuf.height

            var quadBuf = extractSubBuffer(from: sheetBuf, x0: x0, y0: y0, width: x1 - x0, height: y1 - y0)
            removeChromaBackgroundAndDespill(&quadBuf)

            guard let bbox = tightBoundingBox(of: quadBuf, alphaThreshold: 16) else {
                throw NSError(domain: "SpriteProcessor", code: 10, userInfo: [
                    NSLocalizedDescriptionKey: "Empty bounding box for \(q.id)"
                ])
            }

            let croppedBuf = extractSubBuffer(
                from: quadBuf,
                x0: bbox.minX,
                y0: bbox.minY,
                width: bbox.width,
                height: bbox.height
            )
            let croppedCG = try makeCGImage(from: croppedBuf)
            let outputCG = try renderAlignedCanvas(
                croppedImage: croppedCG,
                canvasSize: 256,
                maxContentWidth: 236,
                maxContentHeight: q.targetHeight,
                alignment: q.alignment,
                interpolation: .high
            )

            let outPath = "\(spritesOutputDir)/\(q.id).png"
            try writePNG(outputCG, to: outPath)

            let label = "\(q.id) [\(q.alignment.rawValue)] \(bbox.width)x\(bbox.height)"
            lock.lock()
            indexedQA[job.index] = (label: label, image: outputCG)
            indexedFiles[job.index] = (
                path: outPath,
                width: outputCG.width,
                height: outputCG.height,
                info: "crop=\(bbox.width)x\(bbox.height) align=\(q.alignment.rawValue)"
            )
            lock.unlock()
        } catch {
            lock.lock()
            if firstError == nil { firstError = error }
            lock.unlock()
        }
    }

    if let firstError { throw firstError }
    for idx in 0..<jobs.count {
        if let qa = indexedQA[idx] { qaItems.append(qa) }
        if let file = indexedFiles[idx] { writtenFiles.append(file) }
    }

    // Process 64x64 Straw Hat menu bar icon
    var iconBuf = try loadImageIntoRGBABuffer(path: iconSourcePath)
    removeChromaBackgroundAndDespill(&iconBuf)
    guard let iconBBox = tightBoundingBox(of: iconBuf, alphaThreshold: 16) else {
        throw NSError(domain: "SpriteProcessor", code: 11, userInfo: [
            NSLocalizedDescriptionKey: "Empty bounding box for straw_hat_icon"
        ])
    }
    let croppedIconBuf = extractSubBuffer(
        from: iconBuf,
        x0: iconBBox.minX,
        y0: iconBBox.minY,
        width: iconBBox.width,
        height: iconBBox.height
    )
    let croppedIconCG = try makeCGImage(from: croppedIconBuf)
    let iconCG = try renderAlignedCanvas(
        croppedImage: croppedIconCG,
        canvasSize: 64,
        maxContentWidth: 58,
        maxContentHeight: 58,
        alignment: .center,
        interpolation: .high
    )
    try writePNG(iconCG, to: iconOutputPath)
    writtenFiles.append((
        path: iconOutputPath,
        width: iconCG.width,
        height: iconCG.height,
        info: "crop=\(iconBBox.width)x\(iconBBox.height) align=center"
    ))

    qaItems.append((label: "straw_hat_icon 64x64 (3x zoom)", image: iconCG))
    // Add a 1:1 native-scale preview cell for straw_hat_icon in the bottom row too.
    let iconNative256 = try renderAlignedCanvas(
        croppedImage: iconCG,
        canvasSize: 256,
        maxContentWidth: 64,
        maxContentHeight: 64,
        alignment: .center,
        interpolation: .none
    )
    qaItems.append((label: "straw_hat_icon (1:1 inside 256)", image: iconNative256))

    try generateQAContactSheet(items: qaItems, outputPath: qaSheetOutputPath)
    writtenFiles.append((
        path: qaSheetOutputPath,
        width: 1680,
        height: ((qaItems.count + 5) / 6) * 256,
        info: "QA contact sheet"
    ))

    print("Processed \(writtenFiles.count) PNG files:")
    for file in writtenFiles {
        print("  \(file.path) -> \(file.width)x\(file.height) (\(file.info))")
    }
}

do {
    try run()
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
