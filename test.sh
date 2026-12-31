#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
T="$(mktemp -d "${TMPDIR:-/tmp}/agent-suite-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
xcrun swiftc -parse-as-library Sources/Store.swift Tests/StoreTests.swift -o "$T/store-tests"
"$T/store-tests"
python3 -B clients/test_client_adapter.py
python3 -B Tests/test_helper.py
xcrun swiftc -parse-as-library Sources/RemoteEndpoint.swift Tests/RemoteEndpointTests.swift -o "$T/endpoint-tests"
"$T/endpoint-tests"
python3 -B RemoteBridge/test_bridge.py
xcrun swiftc -parse-as-library -framework SwiftUI -framework AppKit Sources/Store.swift Sources/GlobalCoordinator.swift Tests/GlobalCoordinatorTests.swift -o "$T/global-tests"
"$T/global-tests"
