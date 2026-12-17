#!/usr/bin/env bash
# Builds web/e2ee.worker.dart.js: the LiveKit end-to-end encryption worker for the web app, compiled
# from the same livekit_client version as the app (pubspec.lock). Run after `flutter pub get`, before
# every `flutter build web`. The output is generated and git-ignored (see docs/CALLS.md).
set -euo pipefail
cd "$(dirname "$0")/.."

VER=$(python3 - <<'PY'
import re
text = open('pubspec.lock').read()
m = re.search(r'\n  livekit_client:\n(?:    .*\n)*?    version: "([^"]+)"', text)
print(m.group(1))
PY
)
# The package directory comes from the resolved package config (relative URIs are relative to .dart_tool/).
PKG=$(python3 - "$VER" <<'PY'
import json, os, urllib.parse
base = os.path.abspath('.dart_tool')
for p in json.load(open(os.path.join(base, 'package_config.json')))['packages']:
    if p['name'] == 'livekit_client':
        uri = urllib.parse.urlparse(p['rootUri'])
        path = uri.path if uri.scheme == 'file' else os.path.join(base, p['rootUri'])
        print(os.path.normpath(path))
        break
PY
)
SRC="$PKG/web"
[ -f "$SRC/e2ee.worker.dart" ] || { echo "livekit_client $VER sources not found at $SRC" >&2; exit 1; }

WORK=.dart_tool/yap_worker
rm -rf "$WORK" && mkdir -p "$WORK"
cp "$SRC"/*.dart "$WORK"/
dart compile js "$WORK/e2ee.worker.dart" -o web/e2ee.worker.dart.js -m
rm -f web/e2ee.worker.dart.js.deps
echo "built web/e2ee.worker.dart.js from livekit_client $VER"
