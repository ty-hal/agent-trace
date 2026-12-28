# AgentTrace builds with the macOS 26.5 SDK: the macOS 27 SDK in this Command Line Tools
# install ships a SwiftUI macro without its plugin.
SDKROOT ?= $(shell xcrun --sdk macosx26.5 --show-sdk-path 2>/dev/null)
export SDKROOT

# shortcut: supply the active toolchain plugin path until CLT fixes TestingMacros discovery.
SWIFT_TEST_PLUGIN_PATH := $(shell dirname "$$(xcrun --find swiftc)")/../lib/swift/host/plugins/testing
SWIFT_TEST_FLAGS := -Xswiftc -plugin-path -Xswiftc "$(SWIFT_TEST_PLUGIN_PATH)"

APP := build/Agent Trace.app
APP_INSTALL_DIR ?= $(HOME)/Applications

STANDARDS_PROJECT := AgentTrace
STANDARDS_CUSTOM_HELP := 1
-include ../make/standards.mk

.PHONY: setup build start test check capture install clean

help:
	@printf '%s\n' 'Agent Trace commands:' \
	  '  make setup    Check the Swift toolchain' \
	  '  make build    Build build/Agent Trace.app' \
	  '  make start    Build and launch build/Agent Trace.app' \
	  '  make test     Run Swift Testing with Command Line Tools' \
	  '  make check    Release build + unit tests' \
	  '  make capture  Render popover/menubar/settings PNGs to artifacts/latest/' \
	  '  make install  Install to ~/Applications and relaunch'

setup:
	swift --version

build:
	./Scripts/build-app.sh release

start: build
	@pkill -x AgentTrace || true
	open "$(APP)"

test:
	./Scripts/check-secondary-skills.sh
	swift test --disable-xctest $(SWIFT_TEST_FLAGS)

check: build test

capture: build
	"$(APP)/Contents/MacOS/AgentTrace" --capture artifacts/latest

install: build
	@pkill -x AgentTrace || true
	mkdir -p "$(APP_INSTALL_DIR)"
	rm -rf "$(APP_INSTALL_DIR)/Agent Trace.app"
	ditto "$(APP)" "$(APP_INSTALL_DIR)/Agent Trace.app"
	open "$(APP_INSTALL_DIR)/Agent Trace.app"

clean:
	rm -rf build .build artifacts
