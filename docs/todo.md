# Tasks

- [x] Package Graphite 08 (AI Quota) and verify the signed release icon.
- [x] Design and verify six Graphite app icon options.
- [x] Render six LLM usage concepts and review at 16px and 32px.
- [x] Add Antigravity quota support through the Google CLI.
- [x] Show Codex banked reset count and available-credit expiry dates.
- [x] Verify all four quota buckets with fixture data and a live CLI call. Build, sign, and launch the app.
- [ ] Verify the popover visually when graphical capture is available.
- [x] Migrate all 37 tests to Swift Testing with Command Line Tools. 36 passed, live CLI check skipped by default.

- [x] Track queued runs, runtime requests, and outstanding delegated work before reporting completion. Confirm completion on a second poll before notifying.

- [x] Rename the Mac app, Swift package, and release artifacts to AgentTrace. Keep the macOS application identifier and existing audit log history.
- [x] Use Agent Trace for the macOS app name. Resolve the cask source bundle from the release archive so older releases still install.

- [x] Retain quota readings across transient failures when the credentials match. Keep refresh throttling independent of data freshness.

## Build notes

On the Command Line Tools installation used for this build, the macOS 27 SDK exposed a SwiftUI macro whose plugin was missing. Building with the installed macOS 26.5 SDK succeeded.

```sh
SDKROOT="$(xcrun --sdk macosx26.5 --show-sdk-path)" ./Scripts/build-app.sh release
```
