#!/bin/sh
# Xcode build phase: writes the version from the root metadata.json into the built Info.plist.
set -eu
METADATA="$SRCROOT/../metadata.json"
VERSION=$(/usr/bin/plutil -extract version raw -o - "$METADATA")
echo "$VERSION" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9]?[0-9])\.(0|[1-9]?[0-9])$' || {
  echo "error: metadata.json version '$VERSION' must be MAJOR.MINOR.PATCH (MINOR and PATCH 0-99)"; exit 1; }
CODE=$(echo "$VERSION" | awk -F. '{print $1*10000 + $2*100 + $3}')
PLIST="$TARGET_BUILD_DIR/$INFOPLIST_PATH"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $CODE.${AIRSHARE_BUILD_NUMBER:-0}" "$PLIST"
