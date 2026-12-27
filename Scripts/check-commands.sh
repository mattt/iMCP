#!/bin/bash
# Checks that imcp has a command for each tool that the app has.
set -euo pipefail

: "${TARGET_BUILD_DIR:?Run this script from the iMCP Xcode build phase.}"
: "${WRAPPER_NAME:?Missing Xcode app wrapper name.}"
: "${EXECUTABLE_NAME:?Missing Xcode executable name.}"

work="$(mktemp -d "${TMPDIR:-/tmp}/imcp-check.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Run a copy. Xcode signs the app after this phase, and an unsigned program can't run on Apple silicon.
# The copy also has its own bundle identifier, so it shares no settings or permissions with iMCP.
app="$work/$WRAPPER_NAME"
cp -cR "$TARGET_BUILD_DIR/$WRAPPER_NAME" "$app" 2>/dev/null ||
    { rm -rf "$app" && cp -R "$TARGET_BUILD_DIR/$WRAPPER_NAME" "$app"; }
rm -rf "$app/Contents/Helpers/iMCP Helper.app" "$app/Contents/XPCServices" "$app/Contents/_CodeSignature"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier co.dododo.iMCP.tool-manifest" "$app/Contents/Info.plist"
if ! codesign --force --deep --sign - "$app" 2>"$work/codesign.log"; then
    cat "$work/codesign.log" >&2
    echo "error: Couldn't sign the copy of iMCP that prints the tool manifest." >&2
    exit 1
fi

if ! env -i HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" IMCP_PRINT_TOOL_MANIFEST=1 \
    "$app/Contents/MacOS/$EXECUTABLE_NAME" >"$work/tools.json"; then
    echo "error: iMCP didn't print its tool manifest." >&2
    exit 1
fi
"$app/Contents/Helpers/imcp" __check-tools "$work/tools.json"
