# Changelog

## macOS 1.6 / iOS 0.2.1 — Public previews

- Global coordinator chat independent of project selection, authenticated queue, real delivery and replies, and visible project registration.
- iPhone: compact native chat status, Liquid Glass composer on supported iOS, keyboard dismissal button and interactive scrolling.
- Existing pairing identity and token schema preserved. Local private HTTPS verified; a paired iPhone sent a global message with 0.2.0.
- Synthetic bridge, transport and local runner tests passed. No unattended remote code execution. Public distributions do not include the host-specific Codex coordinator runner. The iOS IPA needs valid signing; iOS 0.2.1 physical UI remains untested.

## macOS 1.5 / iOS 0.1.0 — Public previews

- Mac administration for private iPhone pairing, expiring QR/eight-digit code, linked device management and revocation.
- Native iPhone project/agent views, coordinator and individual chats, and atomic Keychain binding of endpoint and token.
- Loopback-only bridge, rate-limited pairing, bounded queues and actual coordinator delivery/relay.
- No accounts or Google login. No automatic provider execution; users must configure private HTTPS transport and approve coding in an appropriate agent host. Physical iPhone pairing is not verified.


## 1.4 — Public preview

First public preview with an optional welcome, reopening Help, configurable private data folder, verified local mailbox protocol and synthetic tests. Model launch and provider sessions are not supported by the local bridge; no private project or user data included.
