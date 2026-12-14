# Tasks

- [x] Add Antigravity quota support through the Google CLI.
- [x] Verify all four quota buckets with fixture data and a live CLI call. Build, sign, and launch the app.
- [ ] Verify the popover visually when graphical capture is available.
- [ ] Run the full suite with a toolchain that includes XCTest.

## Build notes

On the Command Line Tools installation used for this build, the macOS 27 SDK exposed a SwiftUI macro whose plugin was missing. Building with the installed macOS 26.5 SDK succeeded.

```sh
SDKROOT="$(xcrun --sdk macosx26.5 --show-sdk-path)" ./Scripts/build-app.sh release
```
