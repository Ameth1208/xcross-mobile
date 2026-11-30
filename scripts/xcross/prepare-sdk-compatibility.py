#!/usr/bin/env python3
"""Apply the local SwiftBuild compatibility fixes to the imported xtool SDK.

Run in WSL. Keeps original SDK settings and linker wrapper beside each file.
No Apple files are downloaded or redistributed.
"""
import argparse
import json
from pathlib import Path
import plistlib
import shutil


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--sdk', type=Path, default=Path.home() / '.swiftpm/swift-sdks/darwin.artifactbundle')
    args = parser.parse_args()
    sdk = args.sdk.resolve(strict=True)
    wrapper = sdk / 'toolset/bin/ld64.lld'
    original = 'exec "$bin_dir/orig/ld64.lld" "$@"'
    replacement = 'exec python3 "$bin_dir/xcross-ld64-bridge.py" "$@"'
    text = wrapper.read_text()
    if original not in text and replacement not in text:
        raise SystemExit('Unrecognized SDK linker wrapper; no changes applied.')
    settings = sorted(sdk.glob('Developer/Platforms/iPhoneOS.platform/Developer/SDKs/*.sdk/SDKSettings.*'))
    settings = [p for p in settings if p.suffix in {'.json', '.plist'}]
    if not settings:
        raise SystemExit('Missing iOS SDK settings; no changes applied.')
    bridge = Path(__file__).with_name('ld64-archive-bridge.py')
    shutil.copy2(bridge, wrapper.with_name('xcross-ld64-bridge.py'))
    for path in [wrapper, *settings]:
        backup = path.with_name(path.name + '.xcross-backup')
        if not backup.exists():
            shutil.copy2(path, backup)
    wrapper.write_text(text.replace(original, replacement))
    for path in settings:
        raw = path.read_bytes()
        data = json.loads(raw) if path.suffix == '.json' else plistlib.loads(raw)
        defaults = data.setdefault('DefaultProperties', {})
        defaults.update(GENERATE_TEXT_BASED_STUBS='NO', GENERATE_INTERMEDIATE_TEXT_BASED_STUBS='NO')
        path.write_bytes((json.dumps(data, indent=2) + '\n').encode() if path.suffix == '.json'
                         else plistlib.dumps(data, fmt=plistlib.FMT_BINARY if raw.startswith(b'bplist') else plistlib.FMT_XML))
    print('SDK compatibility configured. Rebuild with xcm build --configuration release.')


if __name__ == '__main__':
    main()
