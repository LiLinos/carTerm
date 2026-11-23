HOST ?= debian_NAS
REMOTE ?=
INPUT ?=
DERIVED := $(CURDIR)/out/DerivedData
APP := $(DERIVED)/Build/Products/Debug/S1Terminal.app
LOG := $(HOME)/Library/Logs/carTerm/S1-events.log

.PHONY: project build run stop clean

project:
	xcodegen generate --quiet

build: project
	xcodebuild -project S1Terminal.xcodeproj -scheme S1Terminal -configuration Debug \
		-derivedDataPath $(DERIVED) -destination 'platform=macOS,arch=arm64' build -quiet

# Launched through LaunchServices (clean launchd environment, like a Finder launch);
# the event log goes to ~/Library/Logs/carTerm (no TCC prompt, unlike ~/Documents)
run: build stop
	@mkdir -p "$(dir $(LOG))"
	@echo "events -> $(LOG)"
	@open -n "$(APP)" --args -log "$(LOG)" -host "$(HOST)" $(if $(REMOTE),-remote "$(REMOTE)") $(if $(INPUT),-input "$(INPUT)")

stop:
	@pkill -x S1Terminal || true

clean:
	rm -rf out S1Terminal.xcodeproj Generated
