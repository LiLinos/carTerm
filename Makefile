# carTerm — see docs/technical-design.md §9.3.
DERIVED   := $(CURDIR)/build/DerivedData
DEBUG_APP := $(DERIVED)/Build/Products/Debug/CarTerm.app
REL_APP   := $(DERIVED)/Build/Products/Release/CarTerm.app
INSTALL_DIR ?= /Applications
# Release version; defaults to project.yml's MARKETING_VERSION (CI passes the tag).
VERSION ?= $(shell sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)
# Sparkle compares build numbers: the version itself, so rebuilding an old tag cannot look newer.
BUILD_NUMBER ?= $(VERSION)
# Where updates come from; empty builds an app without the updater (technical-design.md §9.9).
FEED_URL ?=
# Code signing identity: "-" (ad-hoc) unless given; the release workflow gives the release
# certificate and the keychain file it is in. `make install` uses this Mac's
# "Apple Development" certificate when there is one, so privacy permissions (Screen Recording,
# Accessibility) survive rebuilds and updates (technical-design.md §9.5). Override: SIGN_ID=…
SIGN_ID ?= -
SIGN_KEYCHAIN ?=
# `make run` / `make install` quit every running carTerm first: run inside one, they would end
# their own terminal half way (install could remove the app without copying the new one).
NOT_IN_CARTERM = @p=$$PPID; while [ "$${p:-1}" -gt 1 ]; do \
	case "$$(ps -o comm= -p $$p)" in */CarTerm.app/*) \
	echo "请在 carTerm 之外的终端里运行（它会先退出 carTerm，连同正在运行它的这个终端）。" >&2; exit 1 ;; esac; \
	p=$$(ps -o ppid= -p $$p | tr -d ' '); done
LOCAL_SIGN_ID := $(or $(shell security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ {print $$2; exit}'),-)
XCB := xcodebuild -project CarTerm.xcodeproj -scheme CarTerm -derivedDataPath $(DERIVED) \
       -destination 'platform=macOS,arch=arm64' -quiet

.PHONY: bootstrap project build test run release dist install logs clean icon-preview screenshots l10n l10n-check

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
	cd Packages/CarTermKit && ../../Scripts/dev/no-tty.pl xcrun swift test $(TEST_FLAGS)

run: build
	$(NOT_IN_CARTERM)
	@pkill -x CarTerm || true
	@sleep 0.5
	open -n "$(DEBUG_APP)"

release: project
	$(XCB) -configuration Release MARKETING_VERSION=$(VERSION) CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) SPARKLE_FEED_URL="$(FEED_URL)" build
	Scripts/dist/trim-sparkle.sh "$(REL_APP)"
	codesign --force --deep $(if $(SIGN_KEYCHAIN),--keychain "$(SIGN_KEYCHAIN)") --sign "$(SIGN_ID)" "$(REL_APP)"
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

# The app icon is an Icon Composer document, App/Resources/AppIcon.icon (technical-design.md
# §13 图标); Xcode compiles it. This draws it in each of the system's icon styles into
# build/icon/, to look at after an edit.
ICTOOL := $(shell xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool
icon-preview:
	@mkdir -p build/icon
	@for r in Default Dark TintedLight TintedDark ClearLight ClearDark; do \
	  "$(ICTOOL)" App/Resources/AppIcon.icon --export-image --output-file build/icon/$$r.png \
	    --platform macOS --rendition $$r --width 512 --height 512 --scale 2 >/dev/null || exit 1; done
	@echo "build/icon/: Default Dark TintedLight TintedDark ClearLight ClearDark"

# Live log of the running app.
logs:
	log stream --style compact --predicate 'subsystem == "dev.carterm.CarTerm"'

clean:
	rm -rf build CarTerm.xcodeproj App/Generated

# README screenshots in demo mode (technical-design.md §9.7). Run outside carTerm.
screenshots:
	Scripts/dev/screenshots.sh
