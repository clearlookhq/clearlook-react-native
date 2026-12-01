#!/bin/sh
# Copies the Clearlook iOS SDK (sdk/ios) into this package, so it ships on its own (npm can't reach
# sdk/ios). Run it after changing sdk/ios.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
core="$here/../../ios/Sources"
rm -rf "$here/Core" "$here/ClearlookCrashC"
mkdir -p "$here/Core" "$here/ClearlookCrashC/include"
cp "$core"/Clearlook/*.swift "$here/Core/"
cp "$core/Clearlook/PrivacyInfo.xcprivacy" "$here/Core/PrivacyInfo.xcprivacy"
cp "$core/ClearlookCrashC/clearlook_crash.c" "$here/ClearlookCrashC/"
cp "$core/ClearlookCrashC/clearlook_core.c" "$here/ClearlookCrashC/"
cp "$core/ClearlookCrashC/include/clearlook_crash.h" "$here/ClearlookCrashC/include/"
cp "$core/ClearlookCrashC/include/clearlook_core.h" "$here/ClearlookCrashC/include/"
cp "$core/ClearlookCrashC/include/ClearlookCrashC.h" "$here/ClearlookCrashC/include/"
echo "Copied the iOS SDK into $here"
