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
