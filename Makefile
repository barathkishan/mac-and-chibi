SWIFT_FLAGS ?= --disable-sandbox
APP_BUNDLE := dist/Mac & Chibi.app
APPLICATIONS_APP := /Applications/Mac & Chibi.app

.PHONY: help build release test app dmg install verify clean

help:
	@echo "Mac & Chibi — Build & Release Targets"
	@echo "  make build    Build debug binary"
	@echo "  make release  Build optimized release binary"
	@echo "  make test     Run XCTest unit suite"
	@echo "  make verify   Run tests, plist/icon checks, and architecture guardrails"
	@echo "  make app      Build and ad-hoc sign dist/Mac & Chibi.app"
	@echo "  make dmg      Build signed .app, compressed DMG, and SHA-256 checksum"
	@echo "  make install  Build and install Mac & Chibi.app into /Applications"
	@echo "  make clean    Remove .build/ and dist/ artifacts"

build:
	swift build $(SWIFT_FLAGS)

release:
	swift build -c release $(SWIFT_FLAGS)

test:
	swift test $(SWIFT_FLAGS)

app:
	SWIFT_BUILD_FLAGS="$(SWIFT_FLAGS)" ./scripts/build_app.sh

dmg:
	SWIFT_BUILD_FLAGS="$(SWIFT_FLAGS)" ./scripts/build_dmg.sh

install: app
	pkill -x MacAndChibi || true
	sleep 0.4
	rm -rf "$(APPLICATIONS_APP)"
	ditto --norsrc --noextattr "$(APP_BUNDLE)" "$(APPLICATIONS_APP)"
	xattr -dr com.apple.FinderInfo "$(APPLICATIONS_APP)" 2>/dev/null || true
	xattr -dr com.apple.ResourceFork "$(APPLICATIONS_APP)" 2>/dev/null || true
	codesign --verify --deep --strict "$(APPLICATIONS_APP)"
	touch "$(APPLICATIONS_APP)"
	open "$(APPLICATIONS_APP)"

verify: test
	@echo "Validating Resources/Info.plist and Resources/AppIcon.icns..."
	plutil -lint Resources/Info.plist
	test -s Resources/AppIcon.icns
	@echo "Checking architecture & product guardrails..."
	@! grep -rnE -i 'luffy|zoro|straw|katana|gomu|gear|meat' Sources/Perception/ Sources/Brain/
	@! grep -rn 'volumeAvailableCapacity' Sources/
	@! grep -rnE 'AVAudio|NSSound|AudioServicesPlay' Sources/
	@! grep -rn 'event\.stage' Sources/Overlay/PetCanvasView.swift
	@! find Sources Resources -iname '*zoro*' | grep -q .
	@! grep -rn '/Users/' Sources/ scripts/ docs/ README.md
	@echo "All verification checks and guardrails passed!"

clean:
	rm -rf .build dist
