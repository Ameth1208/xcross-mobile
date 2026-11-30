#!/usr/bin/env bash
# Build an IPA for local re-signing. No Apple account, certificate or device is used.
set -euo pipefail

XCROSS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$XCROSS_ROOT"

if [[ "$(uname -s)" != Darwin ]]; then
    echo "This script requires macOS/Xcode. On Windows or WSL, use the integrated xcm build command to build through GitHub Actions (see docs/BUILD.md)." >&2
    exit 2
fi
for executable in xcodebuild xcrun python3 ldid; do
    if ! command -v "$executable" >/dev/null 2>&1; then
        echo "Required command missing: $executable. Install Xcode and run: brew install ldid" >&2
        exit 2
    fi
done

XCROSS_CONFIGURATION="${XCROSS_CONFIGURATION:-Release}"
if [[ "$XCROSS_CONFIGURATION" != Release && "$XCROSS_CONFIGURATION" != Debug ]]; then
    echo "XCROSS_CONFIGURATION must be Release or Debug." >&2
    exit 2
fi
XCROSS_BUILD_NUMBER="${XCROSS_BUILD_NUMBER:-1}"
if [[ ! "$XCROSS_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
    echo "XCROSS_BUILD_NUMBER must be a positive integer." >&2
    exit 2
fi
XCROSS_WORK="$XCROSS_ROOT/.xcross-build"
mkdir -p "$XCROSS_WORK/logs" "$XCROSS_ROOT/dist"

# Verify a dispatched commit before dependency resolution or archiving. Local
# macOS builds leave run provenance empty unless it is explicitly supplied.
python3 - <<'PY'
from scripts.xcross.package_ipa import read_build_provenance
read_build_provenance()
PY

python3 scripts/xcross/validate-source.py
python3 -m unittest discover -s scripts/xcross/tests -p 'test_*.py'
python3 -m unittest discover -s cli/tests -p 'test_*.py'
bash tests/refresh-policy/run.sh
bash tests/identity/run.sh

xcodebuild -version | tee "$XCROSS_WORK/logs/toolchain.txt"
xcrun --sdk iphoneos --show-sdk-version | tee -a "$XCROSS_WORK/logs/toolchain.txt"

# Restore the generated-resource symlink after Windows ZIP extraction or checkout.
# Xcode builds SideBackup before copying this resource into the main app.
python3 - <<'PY'
from pathlib import Path
p = Path('AltStore/Resources/SideBackup.ipa')
expected = '../../build/SideBackup.ipa'
if p.is_symlink():
    if str(p.readlink()) != expected:
        raise SystemExit('Unexpected SideBackup resource symlink; refusing to replace it.')
elif p.exists():
    if p.read_text(encoding='utf-8').strip() != expected:
        raise SystemExit('Unexpected SideBackup resource file; refusing to replace it.')
    p.unlink()
    p.symlink_to(expected)
else:
    p.symlink_to(expected)
PY

# Package.resolved is authoritative: fail rather than silently taking newer branches.
xcodebuild -resolvePackageDependencies \
    -project AltStore.xcodeproj -scheme SideStore \
    -clonedSourcePackagesDirPath "$XCROSS_WORK/packages" \
    -onlyUsePackageVersionsFromResolvedFile \
    2>&1 | tee "$XCROSS_WORK/logs/dependencies.log"

# CLI overrides deliberately keep the same bundle identity in Debug and Release.
# The legacy product/executable name stays SideStore to preserve upstream internals.
xcodebuild archive \
    -project AltStore.xcodeproj -scheme SideStore \
    -configuration "$XCROSS_CONFIGURATION" \
    -destination 'generic/platform=iOS' -sdk iphoneos \
    -archivePath "$XCROSS_WORK/XCrossMobile.xcarchive" \
    -derivedDataPath "$XCROSS_WORK/DerivedData" \
    -clonedSourcePackagesDirPath "$XCROSS_WORK/packages" \
    -onlyUsePackageVersionsFromResolvedFile \
    -disableAutomaticPackageResolution \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    AD_HOC_CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM=XYZ0123456 \
    ORG_IDENTIFIER=com.xcross BASE_BUNDLE_ID=com.xcross.mobile \
    MAIN_BUNDLE_IDENTIFIER=com.xcross.mobile APP_GROUP_IDENTIFIER=com.xcross.mobile \
    "CURRENT_PROJECT_VERSION=$XCROSS_BUILD_NUMBER" \
    2>&1 | tee "$XCROSS_WORK/logs/build.log"

python3 scripts/xcross/package_ipa.py \
    --archive "$XCROSS_WORK/XCrossMobile.xcarchive" \
    --output-dir "$XCROSS_ROOT/dist" \
    --toolchain-file "$XCROSS_WORK/logs/toolchain.txt"

echo "Created dist/XCrossMobile.ipa, SHA256SUMS and build-manifest.json. Sign/install locally with: xcm mobile setup dist/XCrossMobile.ipa"
