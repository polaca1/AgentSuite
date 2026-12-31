# Local mailbox protocol

The configured data directory contains `projects/<projectID>/`. The app and helper must use the same directory. Identifiers are validated, writes are atomic, and message records are immutable. Use a private local directory controlled by the same OS user.

- `project.json`: id, name, coordinatorID, updatedAt.
- `agents/<agentID>.json`: id, projectID, displayName, provider, model, role, status, task, detail, updatedAt; optional progress (0–1), parentAgentID, kind, specialty, autoRoute, profileID.
- `activity/<agentID>/<UUID>.json`: id, projectID, agentID, summary, createdAt.
- `messages/<agentID>/<UUID>.json`: id, projectID, agentID, author (user or agent), body, createdAt, coordinatorID, optional replyTo.
- `delivery/<agentID>/<userMessageID>.json`: id, projectID, agentID, coordinatorID, forwardedAt.
- `relay/<agentID>/<userMessageID>.json`: id, projectID, agentID, coordinatorID, replyID, relayedAt. A reply is displayed only when the corresponding delivery and relay exist.
- `profiles/<profileID>.json`: id, projectID, displayName, specialty, kind, role, reviewVersion, score, summary, source, reviewedAt (date string), status=historical and optional model. Profiles are historical records, not live model identities.
- `profile-messages/<profileID>/<UUID>.json`: id, projectID, profileID, author=user, body, createdAt, optional coordinatorID.
- `profile-transfers/<profileID>/<UUID>.json`: id, projectID, profileID, agentID, coordinatorID, transferredAt. The coordinator explicitly assigns the queued question to a genuine new session; normal receipts then apply.

Except historical review dates, timestamps are ISO 8601 UTC. An old heartbeat is shown as stale. Status is self-reported, not direct process detection. No cryptographic authentication is claimed; local users or processes with write access could alter records.
