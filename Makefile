SWIFT_FLAGS ?= --disable-sandbox
APP_BUNDLE := dist/Mac & Chibi.app
APPLICATIONS_APP := /Applications/Mac & Chibi.app

.PHONY: help build release test app dmg install verify validate-pack clean

help:
	@echo "Mac & Chibi — Build & Release Targets"
	@echo "  make build          Build debug binary"
	@echo "  make release        Build optimized release binary"
	@echo "  make test           Run XCTest unit suite"
	@echo "  make validate-pack  Validate bundled CharacterPack assets & manifests"
	@echo "  make verify         Run tests, pack validator, Python checks, and guardrails"
	@echo "  make app            Build and ad-hoc sign dist/Mac & Chibi.app"
	@echo "  make dmg            Build signed .app, compressed DMG, and SHA-256 checksum"
	@echo "  make install        Build and install Mac & Chibi.app into /Applications"
	@echo "  make clean          Remove .build/ and dist/ artifacts"

build:
	swift build $(SWIFT_FLAGS)

release:
	swift build -c release $(SWIFT_FLAGS)

test:
	swift test $(SWIFT_FLAGS)

validate-pack:
	swiftc -O scripts/validate_pack.swift -o /tmp/mac_and_chibi_validate_pack
	/tmp/mac_and_chibi_validate_pack --pack Resources/Characters/luffy
	rm -f /tmp/mac_and_chibi_validate_pack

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

verify: test validate-pack
	@echo "Validating Resources/Info.plist and Resources/AppIcon.icns..."
	plutil -lint Resources/Info.plist
	test -s Resources/AppIcon.icns
	@echo "Checking Python worker & shell helper syntax..."
	python3 -m py_compile server/drop-to-do/server.py server/drop-to-do/notify_mac.py server/drop-to-do/handlers/*.py
	bash -n scripts/chibi-notify.sh
	@echo "Checking strict character-isolation & product guardrails..."
	@! grep -rnE -i 'luffy|rubber|gomu|bazooka|straw|gear|monkey|zoro|katana|meat' \
		Sources/Core/ Sources/Perception/ Sources/Brain/ Sources/CharacterKit/ \
		Sources/DropActions/ Sources/Overlay/ Sources/MenuBar/ Sources/Settings/
	@! grep -rn 'volumeAvailableCapacity' Sources/
	@! grep -rnE 'AVAudio|NSSound|AudioServicesPlay' Sources/
	@! grep -rn 'event\.stage' Sources/Overlay/Rendering/PetCanvasView.swift
	@! find Sources Resources -iname '*zoro*' | grep -q .
	@! grep -rn --exclude-dir=__pycache__ '/Users/' Sources/ scripts/ server/ docs/ README.md
	@echo "All verification checks and guardrails passed!"

clean:
	rm -rf .build dist
