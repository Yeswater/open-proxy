#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

tmp=$(mktemp -d "${TMPDIR:-/tmp}/open-proxy-tests.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

xcrun swiftc -swift-version 5 \
  SubscriptionCore.swift SubscriptionInstaller.swift Tests/main.swift \
  -o "$tmp/subscription-core-tests"
"$tmp/subscription-core-tests"
