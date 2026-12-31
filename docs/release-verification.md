# Release candidate verification

- Native SwiftUI sources compiled on Apple Silicon using Xcode 27.3.
- Editable layered .icon asset compiled using Xcode actool.
- Locally ad-hoc signed app passed strict code-signature verification. No Developer ID certificate or notarization is claimed.
- The build contained the neutral skill guide and Python mailbox helper.
- Swift isolated tests passed (roster, pending profile questions, malformed/path checks and delivery/relay).
- Six isolated fail-closed client tests passed.
- One isolated actual helper protocol integration test passed (register, forward, reply, relay).
- The public welcome/empty state compiles; manual visual verification of the public copy is pending.
- No network provider dispatch, real sessions, live mailbox, GUI launch, or system installation was part of these tests.

The source-only candidate contains a file allowlist, editable SVG/icon resources, tests, documentation and the build recipe. No prior repository history, user store or screenshots are included in the repository source tree. The separate optional Apple Silicon preview ZIP was checked for private binary strings, empty entitlements, architecture, extraction integrity and strict ad-hoc signature. It was not launched or notarized.

## macOS 1.5 iPhone bridge

The administration UI, strict endpoint/QR parser, one-time code and device controls compiled. The public build bundles the standard-library isolated loopback bridge; the local provider-specific development runner is intentionally excluded. The paired device scope warning covers all projects and recent conversations in the selected mailbox. The bridge's synthetic tests use a private temporary store and ephemeral loopback socket. No real service, Tailscale setup, paired device, model request, GUI launch, or real mobile connection was performed. The Apple Silicon preview ZIP passed privacy string scan, no private entitlements, arm64, strict signature and extraction verification.

## macOS 1.6 global coordinator

Independent Goldfish review identified and resolved the send receipt envelope mismatch; rechecked queued/delivered/answered states and actual response identity. Both native and public builds compiled and passed strict ad-hoc signature checks. Synthetic tests passed: Swift project store, QR syntax, global snapshot and send envelope; six client gate tests, one real helper mailbox integration and sixteen bridge tests including authenticated global CLI/loopback contracts. The host-specific local coordinator is excluded from the public build. The optional Apple Silicon preview was scanned, extracted and signature-checked; the active bridge, pairing database, provider sessions and current installation were not changed. Actual UI and paired phone operation remain to be verified after an owner-approved safe restart.
