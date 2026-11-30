#!/usr/bin/env bash
set -euo pipefail
identity_project_root="$(cd "$(dirname "$0")/../.." && pwd)"
identity_test_dir="$(mktemp -d)"
trap 'rm -rf "$identity_test_dir"' EXIT
swiftc "$identity_project_root/Shared/XCrossSigningIdentity.swift" \
  "$identity_project_root/tests/identity/main.swift" -o "$identity_test_dir/identity-tests"
"$identity_test_dir/identity-tests"
