.PHONY: help build start capture

SDKROOT := $(shell xcrun --sdk macosx26.5 --show-sdk-path 2>/dev/null)

help:
	@echo "Runway targets:"
	@echo "  make build    Build release Runway.app"
	@echo "  make start    Build and launch Runway.app"
	@echo "  make capture  Render popover, menubar, and settings screenshots to artifacts/latest/"

build:
	SDKROOT="$(SDKROOT)" ./Scripts/build-app.sh release

start: build
	pkill -x Runway 2>/dev/null || true
	open build/Runway.app

capture: build
	./build/Runway.app/Contents/MacOS/Runway --capture artifacts/latest
