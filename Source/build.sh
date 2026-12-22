#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="../灵序.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
args=()
maps=/Library/Developer/CommandLineTools/usr/include/swift
if [[ -f "$maps/bridging.modulemap" && -f "$maps/module.modulemap" ]]; then
    echo '{"version":0,"roots":[{"type":"file","name":"'"$maps"'/module.modulemap","external-contents":"'"$PWD"'/empty.map"}]}' > fix.yaml
    args=(-vfsoverlay "$PWD/fix.yaml" -Xcc -ivfsoverlay -Xcc "$PWD/fix.yaml")
fi
obj=$(mktemp -d)
clang -x objective-c -fobjc-arc -mmacosx-version-min=14.0 -Wno-deprecated-declarations -c MenuImage.c -o "$obj/menu.o"
swiftc "${args[@]}" -swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path "${TMPDIR:-/tmp}/shitie-cache" -import-objc-header MenuImage.h main.swift Drawer.swift Actions.swift Pins.swift Layout.swift Capture.swift Tools.swift Hotkeys.swift Snip.swift Switches.swift FinderControl.swift History.swift HistoryView.swift Placement.swift Insertion.swift Essentials.swift "$obj/menu.o" -o "$app/Contents/MacOS/ShiLan"
mkdir -p "$app/Contents/Resources"
# Local installs can pin one certificate. Never downgrade a pinned build to ad hoc.
identity="${LINGXU_SIGN_IDENTITY:-}"
if [[ -z "$identity" && -f ../.local-signing-id ]]; then
    identity=$(cat ../.local-signing-id)
    [[ "$identity" =~ ^[0-9A-Fa-f]{40}$ ]] || exit 1
fi
if [[ -n "$identity" ]]; then
    [[ "$identity" =~ ^[0-9A-Fa-f]{40}$ ]] || exit 1
    codesign --force --sign "$identity" --timestamp=none \
      --requirements "=designated => identifier \"local.shilan.mac\" and certificate leaf = H\"$identity\"" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
"$app/Contents/MacOS/ShiLan" --test
