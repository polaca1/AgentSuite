# Agent Suite Remote Bridge

A Python 3.9+ standard-library companion for the existing Agent Suite message store. It has no accounts, provider credentials, shell execution, session discovery, model launch, arbitrary file access, or autonomous replies. It **only** reads the dashboard's allowlisted records and writes immutable user questions. Existing coordinator delivery, transfer and relay receipts determine when a genuine reply becomes visible.

## Local administration

Pass the local Agent Suite **projects** directory (not the enclosing workspace), and a separate private, owner-only state directory:

```sh
python3 -I bridge.py --root /absolute/projects --state-dir /absolute/bridge-state serve --port 8765
python3 -I bridge.py --root /absolute/projects --state-dir /absolute/bridge-state pair-code
python3 -I bridge.py --root /absolute/projects --state-dir /absolute/bridge-state devices
python3 -I bridge.py --root /absolute/projects --state-dir /absolute/bridge-state revoke --device UUID
```

The service always binds IPv4 loopback `127.0.0.1:8765`. For an owner-approved **private** HTTPS Tailscale Serve route, supply the specific machine hostname via `serve --port 8765 --host exact-machine.example.ts.net`. Do not use Tailscale Funnel or a public reverse proxy, port forwarding, plaintext remote HTTP, or a broad Host rule. The bridge does not install or configure Tailscale. It assumes the owner has separately verified the private HTTPS route and access rules. Keep the device logged into that same authorized tailnet. The bridge itself is not a TLS terminator.

The Mac administration UI should request a fresh code only on owner action, display the eight digits as a string including leading zeros, and never persist or log it. QR may encode only the approved HTTPS address and that transient code. Codes expire in 120 seconds; making a new code replaces the old one. Five incorrect guesses block a code and ten exchange attempts per minute are allowed globally (not per IP, because a local proxy can make IPs indistinguishable). A successful code is consumed atomically and returns a random 256-bit bearer token, whose digest alone is stored, valid for 90 days. The iPhone should save the token in Keychain, never the transient code. Local device listing and revocation are available independently of the service. **A linked device can see every project in the supplied Agent Suite projects directory and the retained chat messages for each target; pairing is not a per-project authorization.** Pair only a device you control. The Mac owner can revoke access at any time.

## HTTP v1

All responses use JSON with no-store. There is no CORS, and requests carrying an Origin header, an unapproved Host, path escapes, or transfer encoding are rejected. Only `GET /v1/health` (minimal `{"ok":true}`) and the one-time exchange are unauthenticated. All other data routes require `Authorization: Bearer <token>`.

- `POST /v1/pair` with `{"code":"01234567","deviceName":"iPhone"}`: 200, `{"token":"…","deviceID":"…","expiresAt":"…"}`.
- `GET /v1/coordinator/messages`: 200, `{"coordinator":null,"messages":[]}` when unconfigured, or coordinator metadata (id, displayName, provider, model, status, updatedAt, optional task/detail) and the bounded global conversation. This mailbox is independent of projects.
- `POST /v1/coordinator/messages` with `{"body":"question"}`: 202, the same message envelope as other message queues. It never creates a project, runs a shell command, or starts an agent. The local coordinator must review the request and perform only separately approved work. Its local claim and genuine reply must match the request and coordinator ID; statuses are queued, delivered (claimed), answered.
- `GET /v1/snapshot`: 200, `{"projects":[{id,name,coordinatorID,updatedAt,agents,profiles}]}`; each agent/profile has the allowlisted fields of its corresponding local Swift model.
- `GET /v1/projects/<projectID>/agents/<agentID>/messages` and `GET /v1/projects/<projectID>/profiles/<profileID>/messages`: 200, `{"messages":[{id,author,body,createdAt,replyTo,status}]}`. Status values include `queued`, `delivered`, `awaitingRelay`, `transferred`, `answered`. An agent's unrelayed text is never included.
- `POST` to either messages route with `{"body":"question"}`: 202, `{"message":{id,author,body,createdAt,replyTo,status}}`. A 202 acknowledges the queue, not delivery, model presence, or a reply.
- `POST /v1/logout` with empty body or JSON `{}`: 200, `{"revoked":true}`. This revokes the current device token.

Invalid requests return a stable, non-sensitive `{"error":"…"}` response. Requests are bounded to 16 KiB, text to 8,000 UTF-8 bytes, non-chat listings to 500 records, and responses to 2 MiB. Chat routes intentionally return only a recent window (up to 100 newest stored records per target, gated by existing receipts); older history remains in the local Mac app. A historical profile can also show the real relayed answers within that window. The bridge does not delete records. Remote POST refuses a channel with 100 existing JSON records and reserves a persistent global lifetime budget of 2,000 remote write attempts. It returns 429 `queue_full` without creating another message when these limits apply. Failed or interrupted writes after reservation conservatively consume their slot. This budget is intentionally finite; it cannot be reset remotely. The data store is intentionally trusted to contain only the human-readable status and real messages defined by the Agent Suite protocol; this is not a general-purpose private-data scrubber. Do not write hidden reasoning, secrets, or logs into that store. The bridge never reads arbitrary provider transcripts. Running agents must still use the existing coordinator workflow.

## Global coordinator mailbox (Mac app / local coordinator)

The Mac app uses the same fixed API without starting the service:

```sh
python3 -I bridge.py --root /absolute/projects --state-dir /absolute/bridge-state global-read
printf '%s' '{"body":"Help plan a project."}' | python3 -I bridge.py --root /absolute/projects --state-dir /absolute/bridge-state global-send
```

The app sends JSON on stdin (not command-line arguments). The hidden, fixed `.coordinator` directory under the projects store is excluded from project listings. Requests are immutable JSON records in `messages/<requestUUID>.json` with `id,author:user,body,createdAt,replyTo:null`. The real local coordinator may publish allowlisted metadata to `coordinator.json`, and writes `claims/<requestUUID>.json` with `id,coordinatorID,claimedAt` after the owner's local approval; a genuine reply is `replies/<requestUUID>.json` with `id,requestID,coordinatorID,author:agent,body,createdAt,replyTo`. Claims and replies are **not HTTP write routes**. Replies require matching claim and coordinator IDs and valid chronology. A change of active coordinator does not rewrite previously genuine answers. No project or provider session is created automatically. The local chat and remote chat share the same write limits and read window.

## Verification

Run `python3 -m unittest -v test_bridge` inside this directory. Tests use synthetic data, temporary private state, and an ephemeral loopback socket. They do not read user project data or enable remote access. Live private HTTPS and physical iPhone pairing require a separate owner-approved end-to-end test.
