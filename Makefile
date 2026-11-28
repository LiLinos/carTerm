# carTerm — see docs/technical-design.md §9.3.
DERIVED   := $(CURDIR)/build/DerivedData
DEBUG_APP := $(DERIVED)/Build/Products/Debug/CarTerm.app
REL_APP   := $(DERIVED)/Build/Products/Release/CarTerm.app
INSTALL_DIR ?= /Applications
# Release version; defaults to project.yml's MARKETING_VERSION (CI passes the tag).
VERSION ?= $(shell sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)
BUILD_NUMBER ?= 1
# Code signing identity: "-" (ad-hoc) for release/dist and CI. `make install` uses this Mac's
# "Apple Development" certificate when there is one, so privacy permissions (Screen Recording,
# Accessibility) survive rebuilds and updates (technical-design.md §9.5). Override: SIGN_ID=…
SIGN_ID ?= -
# `make run` / `make install` quit every running carTerm first: run inside one, they would end
# their own terminal half way (install could remove the app without copying the new one).
NOT_IN_CARTERM = @p=$$PPID; while [ "$${p:-1}" -gt 1 ]; do \
	case "$$(ps -o comm= -p $$p)" in */CarTerm.app/*) \
	echo "请在 carTerm 之外的终端里运行（它会先退出 carTerm，连同正在运行它的这个终端）。" >&2; exit 1 ;; esac; \
	p=$$(ps -o ppid= -p $$p | tr -d ' '); done
LOCAL_SIGN_ID := $(or $(shell security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ {print $$2; exit}'),-)
XCB := xcodebuild -project CarTerm.xcodeproj -scheme CarTerm -derivedDataPath $(DERIVED) \
       -destination 'platform=macOS,arch=arm64' -quiet

.PHONY: bootstrap project build test run release dist install logs clean icon screenshots l10n l10n-check

bootstrap:
	@command -v xcodebuild >/dev/null || { echo "Xcode is required (xcode-select --install / App Store)"; exit 1; }
	@command -v xcodegen  >/dev/null || { echo "XcodeGen is required: brew install xcodegen"; exit 1; }
	@test -x /usr/bin/ssh || { echo "/usr/bin/ssh missing"; exit 1; }
	@xcodebuild -version | head -1
	@$(MAKE) project

project:
	xcodegen generate --quiet

build: project
	$(XCB) -configuration Debug build

# SwiftPM through Xcode's toolchain (a swiftly `swift` on PATH does not match the SDK).
# String Catalogs (technical-design.md §9.8): sync from the code / check nothing is missing.
l10n:
	Scripts/dev/l10n.py sync

l10n-check:
	Scripts/dev/l10n.py check

test:
	cd Packages/CarTermKit && xcrun swift test $(TEST_FLAGS)

run: build
	$(NOT_IN_CARTERM)
	@pkill -x CarTerm || true
	@sleep 0.5
	open -n "$(DEBUG_APP)"

release: project
	$(XCB) -configuration Release MARKETING_VERSION=$(VERSION) CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) build
	codesign --force --deep --sign "$(SIGN_ID)" "$(REL_APP)"
	codesign --verify --deep --strict "$(REL_APP)"
	@echo "$(REL_APP)"

# build/dist/carTerm-<version>.dmg (+ .sha256); technical-design.md §9.3, §9.5.
dist: release
	Scripts/dist/make-dmg.sh "$(REL_APP)" "$(VERSION)" "$(CURDIR)/build/dist"

install: SIGN_ID = $(LOCAL_SIGN_ID)
install: release
	$(NOT_IN_CARTERM)
	@pkill -x CarTerm || true
	rm -rf "$(INSTALL_DIR)/CarTerm.app"
	cp -R "$(REL_APP)" "$(INSTALL_DIR)/"
	@echo "installed to $(INSTALL_DIR)/CarTerm.app"

# Regenerates the app icon set from Scripts/dev/make-icon.swift.
ICONSET := App/Resources/Assets.xcassets/AppIcon.appiconset
icon:
	@mkdir -p "$(ICONSET)"
	xcrun swift Scripts/dev/make-icon.swift "$(ICONSET)/icon_1024.png"
	@for s in 64 128 256 512; do sips -z $$s $$s "$(ICONSET)/icon_1024.png" --out "$(ICONSET)/icon_$$s.png" >/dev/null; done
	@# 16 and 32 px have a drawing of their own: a larger prompt that survives the scaling.
	xcrun swift Scripts/dev/make-icon.swift build/icon-small.png small
	@for s in 16 32; do sips -z $$s $$s build/icon-small.png --out "$(ICONSET)/icon_$$s.png" >/dev/null; done
	@echo "icon set updated"

# Live log of the running app.
logs:
	log stream --style compact --predicate 'subsystem == "dev.carterm.CarTerm"'

clean:
	rm -rf build CarTerm.xcodeproj App/Generated

# README screenshots in demo mode (technical-design.md §9.7). Run outside carTerm.
screenshots:
	Scripts/dev/screenshots.sh
