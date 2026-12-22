#!/usr/bin/env swift

import CoreGraphics
import Foundation
import ImageIO

// MARK: - Universal Pose & Schema Definitions

private let minimalRequiredPoses: [String] = [
    "idle_stand",
    "idle_sit",
    "walk_1",
    "walk_2",
    "nap",
    "jump_up",
    "drag_dangle",
    "catch_happy"
]

private let allUniversalPoses: [String] = [
    "idle_sit", "idle_stand", "idle_blink", "idle_quirk_a", "idle_quirk_b",
    "walk_1", "walk_2", "walk_a", "walk_b",
    "stroll_0", "stroll_1", "stroll_2", "stroll_3",
    "run_0", "run_1", "run_2", "run_3", "run_4", "run_5",
    "jump_crouch", "jump_up", "fall_straight", "air_tumble", "wall_bonk", "somersault_joy", "drag_dangle",
    "wall_cling", "wall_climb_0", "wall_climb_1",
    "climb_reach_left", "climb_pull_left", "climb_reach_right", "climb_pull_right",
    "wall_slide_down", "wall_ledge_vault",
    "perch_sit", "hang_tired", "hang_play_0", "hang_play_1", "peek_anchor",
    "notch_peek_0", "notch_peek_1", "notch_peek_2", "notch_peek_3",
    "notch_invert_0", "notch_invert_1", "notch_invert_2", "notch_invert_3",
    "search_hang_0", "search_hang_1",
    "nap", "stretch_yawn", "full_energy", "high_load", "overheated", "milestone_rare",
    "shocked_loud", "catch_happy", "drop_ready",
    "phone_look_up", "phone_leap_catch", "phone_victory",
    "ability_windup", "ability_active", "ability_flourish", "ability_strike",
    "wind_brace", "recover_breath"
]

private let validTraversalStyles: Set<String> = ["elasticTether", "dashJump", "floatGlide"]
private let validCursorTeaseStyles: Set<String> = ["tetherBoop", "quickStepPose", "playfulWave"]
private let validFlourishStyles: Set<String> = ["tetherStretch", "martialForm", "cheerSpin"]
private let validCleanupBurstStyles: Set<String> = ["tetherStrike", "sparkleWave"]
private let scaleSuffixes: [String] = ["", "@3x", "@2x"]
private let pngMagicBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

private struct MotionProfileDTO: Decodable {
    let squashElasticity: Double?
    let springStiffness: Double?
    let springDamping: Double?
    let bounceRestitution: Double?
    let speedMultiplier: Double?
    let climbCadence: Double?
    let gravityScale: Double?
    let canWallBounce: Bool?
    let canMenuBarHang: Bool?
}

private struct AbilityProfileDTO: Decodable {
    let traversalStyle: String?
    let cursorTeaseStyle: String?
    let flourishStyle: String?
    let cleanupBurstStyle: String?
    let maxTetherReach: Double?
    let usesTetherForHighAnchors: Bool?
}

private struct SpriteMetricsDTO: Decodable {
    let leftInset: Double?
    let rightInset: Double?
    let topInset: Double?
    let bottomInset: Double?
    let isTopAnchored: Bool?
    let visualTopRatio: Double?
    let visualBottomRatio: Double?
}

private struct ManifestDTO: Decodable {
    let formatVersion: Int?
    let id: String
    let displayName: String
    let author: String?
    let tagline: String?
    let motionProfile: MotionProfileDTO?
    let abilityProfile: AbilityProfileDTO?
    let traversalStyle: String?
    let menuBarIconName: String?
    let spriteFileOverrides: [String: String]?
    let spriteMetrics: [String: SpriteMetricsDTO]?
}

private enum FlexiblePhraseValue: Decodable {
    case single(String)
    case multiple([String])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let array = try? container.decode([String].self) {
            self = .multiple(array)
        } else {
            self = .single(try container.decode(String.self))
        }
    }

    var values: [String] {
        switch self {
        case .single(let value): return [value]
        case .multiple(let array): return array
        }
    }
}

// MARK: - Validation Helpers

struct ValidationReport {
    var errors: [String] = []
    var warnings: [String] = []
    var checkedPNGCount: Int = 0
    var mappedUniversalPoseCount: Int = 0
}

private func printUsage() {
    print("""
    Usage: swift scripts/validate_pack.swift --pack <path-to-character-pack> [--strict]

    Validates a Mac & Chibi character pack directory or .chibipack bundle:
      - manifest.json v2/v1 schema & profile bounds
      - bubbles.json structure & non-empty phrases
      - minimal required universal poses (\(minimalRequiredPoses.count) core poses)
      - PNG signature, CoreGraphics decode integrity, and non-empty alpha pixels
    """)
}

private func sanitizeBaseFilename(_ raw: String?) -> String? {
    guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty,
          !trimmed.contains("/"),
          !trimmed.contains("\\"),
          !trimmed.contains("..") else {
        return nil
    }
    if trimmed.lowercased().hasSuffix(".png") {
        trimmed = String(trimmed.dropLast(4))
    }
    return trimmed.isEmpty ? nil : trimmed
}

private func resolveSpriteFile(
    poseID: String,
    overrideName: String?,
    spritesDir: URL,
    fileManager: FileManager
) -> URL? {
    var candidates: [String] = []
    if let cleanOverride = sanitizeBaseFilename(overrideName) {
        candidates.append(cleanOverride)
    }
    if !candidates.contains(poseID) {
        candidates.append(poseID)
    }

    for base in candidates {
        for suffix in scaleSuffixes {
            let url = spritesDir.appendingPathComponent("\(base)\(suffix).png", isDirectory: false)
            if fileManager.fileExists(atPath: url.path) {
                return url
            }
        }
    }
    return nil
}

private func validatePNG(at url: URL, label: String, report: inout ValidationReport) {
    report.checkedPNGCount += 1

    guard let data = try? Data(contentsOf: url) else {
        report.errors.append("PNG unreadable: \(label)")
        return
    }
    guard data.count >= pngMagicBytes.count,
          Array(data.prefix(pngMagicBytes.count)) == pngMagicBytes else {
        report.errors.append("Invalid PNG header signature: \(label)")
        return
    }

    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        report.errors.append("CoreGraphics failed to decode PNG: \(label)")
        return
    }

    let width = cgImage.width
    let height = cgImage.height
    guard width > 0, height > 0 else {
        report.errors.append("PNG has zero dimensions (\(width)x\(height)): \(label)")
        return
    }

    if width < 16 || height < 16 {
        report.warnings.append("PNG is unusually small (\(width)x\(height)): \(label)")
    } else if width > 2048 || height > 2048 {
        report.warnings.append("PNG is very large (\(width)x\(height)); consider <= 512x512 for low memory: \(label)")
    }

    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
              data: &pixels,
              width: width,
              height: height,
              bitsPerComponent: 8,
              bytesPerRow: width * 4,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
          ) else {
        report.errors.append("Failed to allocate RGBA inspection context for PNG: \(label)")
        return
    }

    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

    var visiblePixels = 0
    for i in stride(from: 3, to: pixels.count, by: 4) {
        if pixels[i] > 16 {
            visiblePixels += 1
            break
        }
    }

    if visiblePixels == 0 {
        report.errors.append("PNG has empty alpha (0 visible pixels): \(label)")
    }
}

private func validateRange(_ value: Double?, name: String, min: Double, max: Double, report: inout ValidationReport) {
    guard let value else { return }
    if !value.isFinite || value < min || value > max {
        report.errors.append("Manifest field '\(name)' (\(value)) out of valid range [\(min)...\(max)].")
    }
}

private func validatePack(at packURL: URL) -> ValidationReport {
    var report = ValidationReport()
    let fm = FileManager.default
    let standardized = packURL.standardizedFileURL

    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: standardized.path, isDirectory: &isDir), isDir.boolValue else {
        report.errors.append("Pack path is not an existing directory: \(standardized.path)")
        return report
    }

    // 1. Validate manifest.json
    let manifestURL = standardized.appendingPathComponent("manifest.json", isDirectory: false)
    var decodedManifest: ManifestDTO?
    if !fm.fileExists(atPath: manifestURL.path) {
        report.errors.append("Missing required manifest.json at \(manifestURL.lastPathComponent)")
    } else {
        do {
            let data = try Data(contentsOf: manifestURL)
            let manifest = try JSONDecoder().decode(ManifestDTO.self, from: data)
            decodedManifest = manifest

            let trimmedID = manifest.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedID.isEmpty || trimmedID.contains("/") || trimmedID.contains("\\") || trimmedID.contains("..") {
                report.errors.append("Manifest 'id' must be non-empty and path-safe.")
            }

            let trimmedName = manifest.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedName.isEmpty {
                report.errors.append("Manifest 'displayName' must be non-empty.")
            }

            if let version = manifest.formatVersion {
                if version < 1 {
                    report.errors.append("Manifest 'formatVersion' must be >= 1 (got \(version)).")
                } else if version < 2 {
                    report.warnings.append("Manifest uses legacy formatVersion \(version); consider upgrading to formatVersion 2.")
                }
            } else {
                report.warnings.append("Manifest omits 'formatVersion'; defaulting to v2.")
            }

            if let motion = manifest.motionProfile {
                validateRange(motion.squashElasticity, name: "motionProfile.squashElasticity", min: 0.0, max: 3.0, report: &report)
                validateRange(motion.springStiffness, name: "motionProfile.springStiffness", min: 10.0, max: 2000.0, report: &report)
                validateRange(motion.springDamping, name: "motionProfile.springDamping", min: 1.0, max: 200.0, report: &report)
                validateRange(motion.bounceRestitution, name: "motionProfile.bounceRestitution", min: 0.0, max: 1.0, report: &report)
                validateRange(motion.speedMultiplier, name: "motionProfile.speedMultiplier", min: 0.2, max: 3.0, report: &report)
                validateRange(motion.climbCadence, name: "motionProfile.climbCadence", min: 0.05, max: 3.0, report: &report)
                validateRange(motion.gravityScale, name: "motionProfile.gravityScale", min: 0.1, max: 3.0, report: &report)
            }

            if let ability = manifest.abilityProfile {
                if let style = ability.traversalStyle, !validTraversalStyles.contains(style) {
                    report.errors.append("Unknown abilityProfile.traversalStyle '\(style)'. Expected one of: \(validTraversalStyles.sorted().joined(separator: ", ")).")
                }
                if let tease = ability.cursorTeaseStyle, !validCursorTeaseStyles.contains(tease) {
                    report.errors.append("Unknown abilityProfile.cursorTeaseStyle '\(tease)'.")
                }
                if let flourish = ability.flourishStyle, !validFlourishStyles.contains(flourish) {
                    report.errors.append("Unknown abilityProfile.flourishStyle '\(flourish)'.")
                }
                if let burst = ability.cleanupBurstStyle, !validCleanupBurstStyles.contains(burst) {
                    report.errors.append("Unknown abilityProfile.cleanupBurstStyle '\(burst)'.")
                }
                validateRange(ability.maxTetherReach, name: "abilityProfile.maxTetherReach", min: 0.0, max: 2000.0, report: &report)
            } else if let legacyStyle = manifest.traversalStyle, !validTraversalStyles.contains(legacyStyle) {
                report.warnings.append("Legacy traversalStyle '\(legacyStyle)' detected; consider updating to v2 abilityProfile.")
            }

            if let overrides = manifest.spriteFileOverrides {
                let validPoseSet = Set(allUniversalPoses)
                for (poseKey, fileName) in overrides {
                    if !validPoseSet.contains(poseKey) {
                        report.warnings.append("spriteFileOverrides key '\(poseKey)' is not a standard universal PoseID.")
                    }
                    if sanitizeBaseFilename(fileName) == nil {
                        report.errors.append("Invalid spriteFileOverrides filename '\(fileName)' for pose '\(poseKey)'.")
                    }
                }
            }

            if let metrics = manifest.spriteMetrics {
                for (poseKey, m) in metrics {
                    validateRange(m.leftInset, name: "spriteMetrics.\(poseKey).leftInset", min: 0.0, max: 1.0, report: &report)
                    validateRange(m.rightInset, name: "spriteMetrics.\(poseKey).rightInset", min: 0.0, max: 1.0, report: &report)
                    validateRange(m.topInset, name: "spriteMetrics.\(poseKey).topInset", min: 0.0, max: 1.0, report: &report)
                    validateRange(m.bottomInset, name: "spriteMetrics.\(poseKey).bottomInset", min: 0.0, max: 1.0, report: &report)
                    validateRange(m.visualTopRatio, name: "spriteMetrics.\(poseKey).visualTopRatio", min: 0.0, max: 1.0, report: &report)
                    validateRange(m.visualBottomRatio, name: "spriteMetrics.\(poseKey).visualBottomRatio", min: 0.0, max: 1.0, report: &report)
                }
            }
        } catch {
            report.errors.append("Failed to decode manifest.json: \(error.localizedDescription)")
        }
    }

    // 2. Validate bubbles.json
    let bubblesURL = standardized.appendingPathComponent("bubbles.json", isDirectory: false)
    if !fm.fileExists(atPath: bubblesURL.path) {
        report.errors.append("Missing required bubbles.json at \(bubblesURL.lastPathComponent)")
    } else {
        do {
            let data = try Data(contentsOf: bubblesURL)
            let decoded = try JSONDecoder().decode([String: FlexiblePhraseValue].self, from: data)
            let nonEmptyPhraseCount = decoded.values
                .flatMap(\.values)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .count
            if decoded.isEmpty || nonEmptyPhraseCount == 0 {
                report.errors.append("bubbles.json must contain at least one non-empty phrase entry.")
            }
        } catch {
            report.errors.append("Failed to decode bubbles.json: \(error.localizedDescription)")
        }
    }

    // 3. Validate sprites/ directory & minimal required poses
    let spritesDir = standardized.appendingPathComponent("sprites", isDirectory: true)
    var spritesIsDir: ObjCBool = false
    if !fm.fileExists(atPath: spritesDir.path, isDirectory: &spritesIsDir) || !spritesIsDir.boolValue {
        report.errors.append("Missing required sprites/ directory.")
    } else {
        let overrides = decodedManifest?.spriteFileOverrides ?? [:]

        for requiredPose in minimalRequiredPoses {
            if resolveSpriteFile(
                poseID: requiredPose,
                overrideName: overrides[requiredPose],
                spritesDir: spritesDir,
                fileManager: fm
            ) == nil {
                report.errors.append("Missing minimal required pose sprite: '\(requiredPose)'")
            }
        }

        for pose in allUniversalPoses {
            if resolveSpriteFile(
                poseID: pose,
                overrideName: overrides[pose],
                spritesDir: spritesDir,
                fileManager: fm
            ) != nil {
                report.mappedUniversalPoseCount += 1
            }
        }

        // 4. Validate every PNG file in sprites/ for PNG signature, decode integrity, and non-empty alpha
        if let spriteEntries = try? fm.contentsOfDirectory(
            at: spritesDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            let pngFiles = spriteEntries
                .filter { $0.pathExtension.lowercased() == "png" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }

            if pngFiles.isEmpty {
                report.errors.append("No .png files found inside sprites/.")
            } else {
                for pngURL in pngFiles {
                    validatePNG(at: pngURL, label: "sprites/\(pngURL.lastPathComponent)", report: &report)
                }
            }
        }
    }

    // 5. Optional menu bar icon validation if present
    if let iconName = sanitizeBaseFilename(decodedManifest?.menuBarIconName ?? "menubar") {
        let iconCandidates = [
            standardized.appendingPathComponent("\(iconName).png", isDirectory: false),
            standardized.appendingPathComponent("\(iconName)@2x.png", isDirectory: false),
            standardized.appendingPathComponent("sprites/\(iconName).png", isDirectory: false)
        ]
        if let existingIcon = iconCandidates.first(where: { fm.fileExists(atPath: $0.path) }) {
            validatePNG(at: existingIcon, label: existingIcon.lastPathComponent, report: &report)
        } else if decodedManifest?.menuBarIconName != nil {
            report.warnings.append("Declared menuBarIconName '\(iconName)' not found on disk (will fall back to default menu bar symbol).")
        }
    }

    return report
}

// MARK: - CLI Entry Point

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args.contains("--help") || args.contains("-h") {
    printUsage()
    exit(args.isEmpty ? 1 : 0)
}

var packPath: String?
var strictMode = false
var index = 0
while index < args.count {
    let arg = args[index]
    if arg == "--pack", index + 1 < args.count {
        packPath = args[index + 1]
        index += 2
    } else if arg == "--strict" {
        strictMode = true
        index += 1
    } else if !arg.hasPrefix("-"), packPath == nil {
        packPath = arg
        index += 1
    } else {
        fputs("Error: unrecognized argument '\(arg)'\n", stderr)
        printUsage()
        exit(1)
    }
}

guard let resolvedPackPath = packPath, !resolvedPackPath.isEmpty else {
    fputs("Error: missing required --pack <path> argument.\n", stderr)
    printUsage()
    exit(1)
}

let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let packURL = URL(fileURLWithPath: resolvedPackPath, relativeTo: cwd).standardizedFileURL

print("Validating character pack: \(packURL.lastPathComponent)")
let report = validatePack(at: packURL)

print("  Universal pose coverage : \(report.mappedUniversalPoseCount)/\(allUniversalPoses.count)")
print("  Validated PNG assets    : \(report.checkedPNGCount)")

if !report.warnings.isEmpty {
    print("  Warnings (\(report.warnings.count)):")
    for warning in report.warnings {
        print("    [WARN] \(warning)")
    }
}

if !report.errors.isEmpty {
    print("  Errors (\(report.errors.count)):")
    for error in report.errors {
        print("    [FAIL] \(error)")
    }
    print("RESULT: FAILED")
    exit(1)
}

if strictMode && !report.warnings.isEmpty {
    print("RESULT: FAILED (--strict mode with warnings)")
    exit(1)
}

print("RESULT: PASSED")
exit(0)
