#!/bin/bash
# Builds the Debug app and writes screenshots of its windows, with invented data, to a directory.
# See "Screenshots" in Assets/README.md.
set -euo pipefail

usage() {
    echo "Usage: $0 [--draw-in-app] <directory>" >&2
    echo "  --draw-in-app  Draw the windows inside the app, without the materials," >&2
    echo "                 when the screen is locked or the window server can't capture them." >&2
}

directory=""
draw_in_app=""
while [[ $# -gt 0 ]]; do
    case "$1" in
    --draw-in-app) draw_in_app="--draw-in-app" ;;
    -h | --help)
        usage
        exit 0
        ;;
    -*)
        usage
        exit 2
        ;;
    *)
        if [[ -n "$directory" ]]; then
            usage
            exit 2
        fi
        directory="$1"
        ;;
    esac
    shift
done
if [[ -z "$directory" ]]; then
    usage
    exit 2
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
derived_data="$repo_root/.build/screenshots"

# The screenshots don't need iMCP Helper, whose nested Catalyst build is slow.
xcodebuild -quiet -project "$repo_root/iMCP.xcodeproj" \
    -scheme iMCP -configuration Debug -destination "platform=macOS,arch=$(uname -m)" \
    -derivedDataPath "$derived_data" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" EMBED_HOME_HELPER=NO \
    build

app="$derived_data/Build/Products/Debug/iMCP.app/Contents/MacOS/iMCP"
if [[ ! -x "$app" ]]; then
    echo "error: The build did not produce $app." >&2
    exit 1
fi

# Run the executable directly.
# `open` goes through Launch Services, which could activate an installed iMCP
# with the same bundle identifier instead.
# The app exits with a failure status if it couldn't write an image.
if ! "$app" --screenshots "$directory" ${draw_in_app:+"$draw_in_app"}; then
    echo "error: Some screenshots are missing from $directory." >&2
    exit 1
fi
echo "Wrote the screenshots to $directory."
