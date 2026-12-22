# Contributing to Mac & Chibi

Thank you for your interest in contributing to **Mac & Chibi**!

## Requirements

- **macOS 14.0+** (Sonoma or newer)
- **Swift 5.10+** / Xcode 15+

## Common Development Commands

A `Makefile` wraps all build, test, verification, and packaging flows:

```bash
make build      # Debug SwiftPM build
make test       # Run XCTest unit suite
make validate-pack  # Validate bundled CharacterPack assets & manifests
make verify         # Run tests, pack validator, Python checks, and guardrails
make app        # Build & ad-hoc sign "dist/Mac & Chibi.app"
make dmg        # Build signed .app, compressed .dmg installer, and .sha256 checksum
make install    # Build & install "Mac & Chibi.app" into /Applications
```

> **Note:** On local sandboxes that block SwiftPM's nested `sandbox-exec`, the `Makefile` defaults `SWIFT_FLAGS ?= --disable-sandbox`. You can override it anytime (e.g., `make verify SWIFT_FLAGS=""`).

## Non-Negotiable Architecture & Product Guardrails

Every change **must** pass `make verify`:

1. **Strict Character Isolation:** `Sources/Core/`, `Sources/Perception/`, `Sources/Brain/`, `Sources/CharacterKit/`, `Sources/DropActions/`, `Sources/Overlay/`, `Sources/MenuBar/`, and `Sources/Settings/` MUST remain 100% character-agnostic (zero references to specific characters, props, or character-exclusive abilities).
2. **Zero Manual Behavior Modes:** Do NOT add manual mode switches (e.g., "Chase Mode") to the Menu Bar. Autonomy belongs in `UtilityCompanionBrain`.
3. **Zero Single-Click Interruption:** Single-clicking the companion must do nothing and must never steal window focus.
4. **100% Silent:** Zero audio playback APIs (`AVAudio*`, `NSSound`, `AudioServicesPlay*`). Express everything visually + via optional comic bubbles.
5. **Drop-to-Clipboard (Zero History):** Never store or display a clipboard history.
6. **Rejected Scope:** S7 (Low Disk Space monitoring) is explicitly excluded.
7. **No Hardcoded User Paths:** Scripts, docs, and source files must never embed personal `/Users/...` home paths.

## Adding a Future Pluggable CharacterPack

Mac & Chibi is designed so adding a new character never touches `Perception` or `Brain`:

1. Create `Resources/Characters/<id>/`:
   - `manifest.json` (`formatVersion: 2`, `id`, `displayName`, `author`, `tagline`, `traversalStyle`: `elasticTether` | `dashJump` | `floatGlide`, `motionProfile`, `abilityProfile`, `personalityWeights`, `menuBarIconName`).
   - `bubbles.json` (keyed map of reaction arrays; see Luffy's `bubbles.json` for all keys).
   - Menu bar template/color icon PNG (`64x64`) + normalized `256x256` transparent PNG sprites in `sprites/` covering `PoseID.allCases` (or `PoseID.minimalRequiredPoses` for partial packs).
2. Drop the folder as `*.chibipack` into `~/Library/Application Support/MacAndChibi/CharacterPacks/` (no Swift code required!), OR add a Swift pack conforming to `CharacterPack` in `Sources/Characters/<DisplayName>/` and register it in `Sources/App/AppDelegate.swift`.
3. Validate with `swiftc -O scripts/validate_pack.swift -o /tmp/vp && /tmp/vp --pack <path> && rm -f /tmp/vp` (or `make validate-pack`).

## Pull Request Checklist

- [ ] `make verify` passes with zero warnings and zero errors.
- [ ] `./scripts/build_dmg.sh` produces a verified `.app` and `.dmg` when packaging or bundle paths are touched.
- [ ] All new public APIs or behavioral changes include unit tests in `Tests/MacAndChibiTests/`.
- [ ] `CHANGELOG.md` is updated for user-facing changes under `[Unreleased]` or the target release header.
