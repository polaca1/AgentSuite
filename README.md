# Agent Suite

**A native macOS workspace for coordinating cooperative AI agents.**

See what your agents report, organize them by projects and models, and queue questions without keeping every model interface in view. Agent Suite is a Spanish-language SwiftUI app with a local JSON protocol and a lightweight Python skill. It does not run models itself. An optional private iPhone bridge uses a local loopback service.

## What it does

- Projects, coordinators, model groups and individually registered agents or bots.
- Self-reported tasks, progress, activity history and stale-heartbeat state.
- Per-agent chat with coordinator delivery and relay receipts.
- Historical reviewer profiles, with questions queued until a real session claims them.
- Optional passive local message routing, enabled explicitly per coordinator.

No bundled project history, user messages, model sessions, paired devices, or personal credentials are included.

## Get started

**Requirements:** macOS 14.2 or later; Xcode 26 or later with Icon Composer/actool and Swift; Python 3.9 or later.

1. Clone or download the source and build locally:

   ```sh
   ./build.sh
   ```

2. Open the generated `dist/Agent Suite.app` on your own Mac. The build is locally **ad-hoc signed, not Developer ID signed or notarized**. A separately packaged experimental Apple Silicon ZIP may be attached to a GitHub release. The source build is the preferred method. The preview is ad-hoc signed, not Developer ID signed or notarized, and Gatekeeper may block it. Verify the SHA-256 checksum and do not disable system security; use the local source build instead if macOS refuses the preview.
3. Agent Suite starts empty. The brief, optional welcome is reopenable from the Help toolbar button. In the first-run panel, select a private local data directory (or use the default), copy its path, and open the integration guide.
4. Share [the skill](skills/agent-suite/SKILL.md) with the actual coordinator and workers. Every agent registers itself and updates its own state. The first genuine coordinator registers as coordinator; other agents register as workers.

The helper defaults to `~/Library/Application Support/Agent Suite`. When choosing a custom directory, pass it to the helper with `--root "/path/to/private-directory"` or configure `AGENT_SUITE_HOME` in the agent's environment. **The app and skill must point to the same folder.** The app's “Copiar ruta de datos” action copies the current choice.

Example for an actual coordinator to adapt (use real provider/model if known):

```sh
python3 skills/agent-suite/scripts/agent_suite.py register \
  --project ExampleProject --project-name "Example Project" \
  --name "Coordinator" --provider unknown --model unknown \
  --role coordinator --task "Coordinate project" --detail "Ready to register workers"
```

The returned ID belongs to that registration. Keep it in the requesting agent's own session; do not impersonate other agents. Then follow the [skill instructions](skills/agent-suite/SKILL.md).

## How it works

The app reads a local mailbox and writes questions. A registered coordinator forwards them; a cooperating real worker reads its inbox and replies; the coordinator relays that existing response. Historical profiles are not active sessions. A question remains pending until this actual flow completes.

Passive routing only moves local messages and existing responses while the app runs and its coordinator has opted in. It cannot wake a closed session, produce answers, start provider CLIs or guarantee headless operation. The optional [client gate](clients/README.md) intentionally refuses direct provider dispatch.

See the [protocol documentation](docs/protocol.md).

## Privacy and permissions

Agent Suite needs access only to the selected local data directory and its bundled helpers. The optional iPhone bridge stores private pairing state separately under Application Support and uses Tailscale Serve only when enabled. It does not require Accessibility, Screen Recording, Full Disk Access, API keys, or network access for its working local dashboard. Use a directory that is private to your OS account. Do not place it in a shared drive or a public repository. Local records are not a cryptographically authenticated identity; do not grant command authorization based only on their contents.

Do not store secrets, private prompts, credentials, personal logs or sensitive material in progress records. Agent Suite never reads unrelated provider sessions or histories.

## Build and tests

```sh
./build.sh
./test.sh
```

Tests use synthetic records in fresh temporary directories, not your actual mailbox. The build uses the original editable Icon Composer layers and local ad-hoc signing. No GUI is required for compilation or tests.

## Español

Agent Suite permite consultar proyectos, coordinadores, modelos, agentes y bots desde una interfaz nativa. El primer inicio está vacío: elige una carpeta de datos privada, comparte el skill y registra tus agentes reales. Las preguntas quedan en cola hasta recibir una respuesta auténtica; no se ejecutan modelos automáticamente. Usa `--root` en el helper si elegiste una carpeta personalizada.

## License

Agent Suite's original source code and documentation are licensed under the [MIT License](LICENSE). Third-party software, SDKs, services, and trademarks remain subject to their own terms.

## Project status

Public release candidate. An optional Apple Silicon preview is experimental and has not been manually play-tested; build from source when possible. No screenshots are included because the available working data is private.

Design references: [Apple HIG: onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding), [GitHub: about READMEs](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-readmes).

## Optional iPhone pairing (macOS 1.5)

Open Administration, enter your exact private Tailscale Serve HTTPS hostname ending in `.ts.net`, and configure private Serve separately to forward to `127.0.0.1:8765`. Do not use Funnel or public exposure. The app does not configure Tailscale or require an account beyond your chosen transport. The bridge starts only when you click Start, verifies the loopback health endpoint, and generates a temporary eight-digit code/QR expiring after two minutes. Use the iPhone app to scan the QR or enter the host and code; manage or revoke devices in Administration. Stop the bridge whenever you do not need it. The public copy does not bundle a provider-specific development runner. Mobile requests go to the project's real registered coordinator and remain queued until handled; pairing alone does not grant authorization for edits, CLI or provider calls. No automatic startup is installed.

**Pairing scope:** the paired phone can access every project and recent conversation in the selected Agent Suite mailbox (up to 100 records per target). Pair only a device you control. Revoke devices from Administration. Older chat history remains local.

## Global coordinator (macOS 1.6)

The General → Coordinador global tab is independent of projects. It queues requests to create, organize or delegate work and displays the actual coordinator's reported status and genuine replies. New projects appear only upon real registration. The app does not run provider commands or automatically create projects. A locally authorized coordinator must review each request; provider-specific development runners are not bundled in the public build.

### Safe bridge update

Stop only the bridge you own, then close and update the app. Preserve the existing mailbox and private pairing-state directory, including its database. Restart the bridge using exactly the previous local projects root, state directory and approved private HTTPS hostname. Do not delete the database, reset pairings, change Tailscale settings or expose the service publicly. Check local health and the previously linked iPhone; if updating fails, stop the new process and roll back using the same state directory.
