#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_build_dir="$(mktemp -d)"
trap 'rm -rf "$test_build_dir"' EXIT
swiftc "$project_root/SideStore/XCross/Refresh/XCrossRefreshPolicy.swift" \
  "$project_root/SideStore/XCross/Refresh/XCrossProfileDumpReader.swift" \
  "$project_root/tests/refresh-policy/main.swift" -o "$test_build_dir/refresh-policy-tests"
"$test_build_dir/refresh-policy-tests"
