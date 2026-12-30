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
LOCAL_SIGN_ID := $(or $(shell security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ {print $$2; exit}'),-)
XCB := xcodebuild -project CarTerm.xcodeproj -scheme CarTerm -derivedDataPath $(DERIVED) \
       -destination 'platform=macOS,arch=arm64' -quiet

.PHONY: bootstrap project service service-kit build test run release dist install logs clean icon-preview screenshots l10n l10n-check

bootstrap:
	@command -v xcodebuild >/dev/null || { echo "Xcode is required (xcode-select --install / App Store)"; exit 1; }
	@command -v xcodegen  >/dev/null || { echo "XcodeGen is required: brew install xcodegen"; exit 1; }
	@test -x /usr/bin/ssh || { echo "/usr/bin/ssh missing"; exit 1; }
	@xcodebuild -version | head -1
	@$(MAKE) project

project:
	xcodegen generate --quiet

# The service (technical-design.md §23.8), into build/service. Without Rust and Zig the app is
# built without it, and without the setting that needs it; `dist` does not do that.
service:
	@if command -v cargo >/dev/null && command -v zig >/dev/null; then Service/build.sh; \
	elif [ -n "$(NEEDS_SERVICE)" ]; then echo "carterm-service needs Rust and Zig: brew install rust zig" >&2; exit 1; \
	else echo "without carterm-service (brew install rust zig)"; rm -f build/service/carterm-service; fi
	@if command -v zig >/dev/null && [ "$$(rustup target list --installed --toolchain stable 2>/dev/null | grep -c linux-musl)" = 2 ]; then Service/build.sh linux; \
	elif [ -n "$(NEEDS_SERVICE)" ]; then echo "the service for servers needs Rust's parts for Linux: see Service/build.sh" >&2; exit 1; \
	else echo "without the service for servers (see Service/build.sh)"; fi

# What the service knows by itself of carTerm's looks, from the app (technical-design.md §23.12):
# after a change of a theme, of the colouring or of a script for servers; then build again.
service-kit: build
	@"$(CURDIR)/build/DerivedData/Build/Products/Debug/CarTerm.app/Contents/MacOS/CarTerm" --service-kit > build/kit.json && mv build/kit.json Service/src/kit.json

build: project service
	$(XCB) -configuration Debug build

# SwiftPM through Xcode's toolchain (a swiftly `swift` on PATH does not match the SDK).
# String Catalogs (technical-design.md §9.8): sync from the code / check nothing is missing.
l10n:
	Scripts/dev/l10n.py sync

l10n-check:
	Scripts/dev/l10n.py check

test:
	cd Packages/CarTermKit && ../../Scripts/dev/no-tty.pl xcrun swift test $(TEST_FLAGS)
	@if command -v cargo >/dev/null && command -v zig >/dev/null; then Service/build.sh test; fi

# Next to the installed one, which stays; an earlier Debug run gives way (its tabs come back).
run: build
	@Scripts/dev/end-app.sh "$(DEBUG_APP)" >/dev/null
	open -n "$(DEBUG_APP)"

release: project service
	$(XCB) -configuration Release MARKETING_VERSION=$(VERSION) CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) SPARKLE_FEED_URL="$(FEED_URL)" build
	Scripts/dist/trim-sparkle.sh "$(REL_APP)"
	codesign --force --deep $(if $(SIGN_KEYCHAIN),--keychain "$(SIGN_KEYCHAIN)") --sign "$(SIGN_ID)" "$(REL_APP)"
	codesign --verify --deep --strict "$(REL_APP)"
	@echo "$(REL_APP)"

# build/dist/carTerm-<version>.dmg (+ .sha256); technical-design.md §9.3, §9.5.
dist: NEEDS_SERVICE = 1
dist: release
	@"$(REL_APP)/Contents/MacOS/CarTerm" --service-kit | cmp - Service/src/kit.json || { echo "Service/src/kit.json is behind: make service-kit" >&2; exit 1; }
	Scripts/dist/make-dmg.sh "$(REL_APP)" "$(VERSION)" "$(CURDIR)/build/dist"

install: SIGN_ID = $(LOCAL_SIGN_ID)
install: release
	@Scripts/dev/install.sh "$(REL_APP)" "$(INSTALL_DIR)"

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
