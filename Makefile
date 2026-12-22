# Makefile — BeadsTracker
# Compiles BeadsTracker.swift into a macOS app bundle.
#
# Usage:
#   make             — build native-arch BeadsTracker.app (fast, for local dev)
#   make universal   — build universal binary (arm64 + x86_64) via lipo
#   make run         — build, sign and open the app
#   make test        — compile the app sources with tests/*.swift and run the tests
#   make icon        — convert BeadsTracker*.svg → BeadsTracker.icns and .png (requires: brew install librsvg)
#   make clean       — remove the built app, test program and icon scratch files
#   make setup       — one-time repo setup (git hooks, bd bootstrap)

APP_NAME  := BeadsTracker
BUNDLE    := $(APP_NAME).app
BINARY    := $(BUNDLE)/Contents/MacOS/$(APP_NAME)
PLIST_DST := $(BUNDLE)/Contents/Info.plist
RES_DIR   := $(BUNDLE)/Contents/Resources
ICONSET   := $(APP_NAME).iconset
ICNS      := $(APP_NAME).icns
TEST_BIN  := $(APP_NAME)Tests

# Detect host architecture (arm64 on Apple Silicon, x86_64 on Intel)
ARCH   := $(shell uname -m)
TARGET := $(ARCH)-apple-macos13.0
SDK    := $(shell xcrun --sdk macosx --show-sdk-path)

.PHONY: all universal run test icon clean setup

all: $(BUNDLE)
	@echo ""
	@echo "✅  Built $(BUNDLE)  —  run with: make run"

$(BUNDLE): $(wildcard *.swift) Info.plist $(wildcard $(ICNS))
	@echo "→ Compiling $(APP_NAME) for $(TARGET)…"
	@mkdir -p $(BUNDLE)/Contents/MacOS
	@mkdir -p $(RES_DIR)
	swiftc \
		-parse-as-library \
		-sdk "$(SDK)" \
		-target $(TARGET) \
		-O \
		-o "$(BINARY)" \
		*.swift
	@cp Info.plist "$(PLIST_DST)"
	@# Copy icon into bundle if it has been built
	@if [ -f "$(ICNS)" ]; then \
		cp "$(ICNS)" "$(RES_DIR)/AppIcon.icns"; \
		echo "✓  Bundled icon: AppIcon.icns"; \
	fi

# ───────────────────────────────────────────────────────────────────────────
# Icon pipeline: SVG → PNG → .iconset → .icns (and BeadsTracker.png)
# The 16 and 32 px images come from BeadsTracker-small.svg, a bolder drawing
# Requires: brew install librsvg
# ───────────────────────────────────────────────────────────────────────────
icon: $(ICNS)
	@echo "✅  $(ICNS) ready — rebuild the app bundle with: make"

$(ICNS): BeadsTracker.svg BeadsTracker-small.svg
	@echo "→ Converting SVG → PNG → .icns…"
	@command -v rsvg-convert >/dev/null 2>&1 || \
		{ echo "❌ rsvg-convert not found. Install with: brew install librsvg"; exit 1; }
	@mkdir -p $(ICONSET)
	@rsvg-convert -w 1024 -h 1024 BeadsTracker.svg -o _icon_1024.png
	@rsvg-convert -w 16 -h 16 BeadsTracker-small.svg -o $(ICONSET)/icon_16x16.png
	@rsvg-convert -w 32 -h 32 BeadsTracker-small.svg -o $(ICONSET)/icon_16x16@2x.png
	@rsvg-convert -w 32 -h 32 BeadsTracker-small.svg -o $(ICONSET)/icon_32x32.png
	@sips -z 64   64   _icon_1024.png --out $(ICONSET)/icon_32x32@2x.png > /dev/null
	@sips -z 128  128  _icon_1024.png --out $(ICONSET)/icon_128x128.png  > /dev/null
	@sips -z 256  256  _icon_1024.png --out $(ICONSET)/icon_128x128@2x.png > /dev/null
	@sips -z 256  256  _icon_1024.png --out $(ICONSET)/icon_256x256.png  > /dev/null
	@sips -z 512  512  _icon_1024.png --out $(ICONSET)/icon_256x256@2x.png > /dev/null
	@sips -z 512  512  _icon_1024.png --out $(ICONSET)/icon_512x512.png  > /dev/null
	@cp _icon_1024.png $(ICONSET)/icon_512x512@2x.png
	@iconutil -c icns $(ICONSET) -o $(ICNS)
	@mv _icon_1024.png $(APP_NAME).png
	@rm -rf $(ICONSET)

setup:
	@echo "→ Configuring git hooks…"
	@git config core.hooksPath .githooks
	@echo "→ Bootstrapping beads issue tracker…"
	@bd bootstrap
	@echo "✅  Setup complete."

# ───────────────────────────────────────────────────────────────────────────
# Universal binary: arm64 + x86_64 combined with lipo
# Used by the CI release workflow; not needed for local dev
# ───────────────────────────────────────────────────────────────────────────
universal:
	@echo "→ Compiling $(APP_NAME) for arm64…"
	@mkdir -p $(BUNDLE)/Contents/MacOS $(RES_DIR)
	swiftc \
		-parse-as-library \
		-sdk "$(SDK)" \
		-target arm64-apple-macos13.0 \
		-O \
		-o "$(BINARY)-arm64" \
		*.swift
	@echo "→ Compiling $(APP_NAME) for x86_64…"
	swiftc \
		-parse-as-library \
		-sdk "$(SDK)" \
		-target x86_64-apple-macos13.0 \
		-O \
		-o "$(BINARY)-x86_64" \
		*.swift
	@echo "→ Creating universal binary with lipo…"
	lipo -create -output "$(BINARY)" "$(BINARY)-arm64" "$(BINARY)-x86_64"
	@rm "$(BINARY)-arm64" "$(BINARY)-x86_64"
	@cp Info.plist "$(PLIST_DST)"
	@if [ -f "$(ICNS)" ]; then \
		cp "$(ICNS)" "$(RES_DIR)/AppIcon.icns"; \
		echo "✓  Bundled icon: AppIcon.icns"; \
	fi
	@echo ""
	@echo "✅  Built universal $(BUNDLE)  —  run with: make run"
	@echo "    $(lipo -archs \"$(BINARY)\")"

# Signed, or macOS may not let bd reach a Dolt server on another computer: scripts/sign-local.sh
run: $(BUNDLE)
	@./scripts/sign-local.sh "$(BUNDLE)"
	open "$(BUNDLE)"

# ───────────────────────────────────────────────────────────────────────────
# Tests: the app sources plus tests/*.swift, built into a separate program.
# Always recompiled, so a rerun never uses an out-of-date test program.
# TESTING leaves out the app's @main; tests/TestRunner.swift has its own.
# ───────────────────────────────────────────────────────────────────────────
test:
	@echo "→ Compiling $(TEST_BIN) for $(TARGET)…"
	@rm -f "$(TEST_BIN)"
	swiftc \
		-parse-as-library \
		-sdk "$(SDK)" \
		-target $(TARGET) \
		-D TESTING \
		-o "$(TEST_BIN)" \
		*.swift tests/*.swift
	@./$(TEST_BIN)

clean:
	@rm -rf "$(BUNDLE)" "$(TEST_BIN)" $(ICONSET) _icon_1024.png
	@echo "✔  Cleaned."
