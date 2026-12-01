#!/bin/sh
# Copies the Clearlook Android SDK (sdk/android) into this plugin, so the plugin builds on its own
# (pub.dev and npm can't reach sdk/android). Run it after changing sdk/android.
set -e
here="$(cd "$(dirname "$0")" && pwd)"
core="$here/../../android/clearlook/src/main"
rm -rf "$here/core"
mkdir -p "$here/core"
cp -R "$core/kotlin" "$here/core/kotlin"
cp -R "$core/cpp" "$here/core/cpp"
echo "synced the Android core into $here/core"
