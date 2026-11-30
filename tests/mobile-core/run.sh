#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/../.." && pwd)"
swift_compiler="${SWIFTC:-swiftc}"
test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT
"$swift_compiler" -parse-as-library \
    "$project_root/Mobile/Sources/Engine/XCrossSigningModels.swift" \
    "$project_root/Mobile/Sources/App/XCrossMobileState.swift" \
    "$project_root/tests/mobile-core/StateChecks.swift" \
    -o "$test_dir/state-checks"
"$test_dir/state-checks"
"$swift_compiler" \
    "$project_root/Mobile/Sources/App/XCrossRefreshPolicy.swift" \
    "$project_root/Mobile/Sources/App/XCrossProfileDumpReader.swift" \
    "$project_root/tests/refresh-policy/main.swift" \
    -o "$test_dir/policy-checks"
"$test_dir/policy-checks"
