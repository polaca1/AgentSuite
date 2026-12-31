#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
B="$(mktemp -d "${TMPDIR:-/tmp}/agent-suite-build.XXXXXX")"
trap 'rm -rf "$B"' EXIT
A="$B/Agent Suite.app"
OUT="${OUTPUT_DIR:-$PWD/dist}"
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources/AgentSuiteSkill/scripts" "$A/Contents/Resources/RemoteBridge"
cp Sources/Info.plist "$A/Contents/Info.plist"
cp RemoteBridge/bridge.py "$A/Contents/Resources/RemoteBridge/bridge.py"
cp skills/agent-suite/SKILL.md "$A/Contents/Resources/AgentSuiteSkill/"
cp skills/agent-suite/scripts/agent_suite.py "$A/Contents/Resources/AgentSuiteSkill/scripts/"
xcrun actool --compile "$A/Contents/Resources" --output-format human-readable-text --warnings --errors --notices --output-partial-info-plist "$B/partial.plist" --app-icon AppIcon --platform macosx --minimum-deployment-target 14.2 --target-device mac --development-region es "$PWD/Sources/AppIcon.icon"
python3 - "$A/Contents/Info.plist" "$B/partial.plist" <<'PY'
import plistlib,sys
from pathlib import Path
p,q=map(Path,sys.argv[1:]);v=plistlib.loads(p.read_bytes());v.update(plistlib.loads(q.read_bytes()));p.write_bytes(plistlib.dumps(v))
PY
xcrun swiftc -swift-version 5 -parse-as-library -O -framework SwiftUI -framework AppKit -framework CoreImage Sources/Store.swift Sources/RemoteEndpoint.swift Sources/GlobalCoordinator.swift Sources/RemoteAdmin.swift Sources/AgentSuite.swift -o "$A/Contents/MacOS/AgentSuite"
codesign --force --sign - "$A"
codesign --verify --deep --strict "$A"
mkdir -p "$OUT"
if [[ -e "$OUT/Agent Suite.app" ]]; then echo "Output already exists; choose an empty OUTPUT_DIR."; exit 1; fi
ditto "$A" "$OUT/Agent Suite.app"
codesign --verify --deep --strict "$OUT/Agent Suite.app"
printf 'Built and ad-hoc signed: %s\n' "$OUT/Agent Suite.app"
