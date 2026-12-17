#!/usr/bin/env bash
# Regenerates web/e2ee.worker.dart.js from the livekit_client version in pubspec.lock.
# The worker sources come from the pub cache (package web/ dir); they are copied to worker/ so
# `dart compile js` resolves the same package versions as the app. Run after `flutter pub get`.
set -euo pipefail
cd "$(dirname "$0")/.."
VER=$(python3 -c "import re,sys;t=open('pubspec.lock').read();print(re.search(r'\n  livekit_client:\n(?:    .*\n)*?    version: \"([^\"]+)\"',t).group(1))")
SRC="$HOME/.pub-cache/hosted/pub.dev/livekit_client-$VER/web"
rm -rf worker && mkdir worker && cp "$SRC"/*.dart worker/
dart compile js worker/e2ee.worker.dart -o web/e2ee.worker.dart.js -m
rm -f web/e2ee.worker.dart.js.deps
echo "built web/e2ee.worker.dart.js from livekit_client $VER"
