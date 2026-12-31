#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
T="$(mktemp -d "${TMPDIR:-/tmp}/agent-suite-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
xcrun swiftc -parse-as-library Sources/Store.swift Tests/StoreTests.swift -o "$T/store-tests"
"$T/store-tests"
python3 -B clients/test_client_adapter.py
python3 -B Tests/test_helper.py
