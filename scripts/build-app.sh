#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP="$ROOT/dist/JPortal Mac.app"
CONTENTS="$APP/Contents"

rm -rf "$APP" "$ROOT/dist/JPortal-Mac.zip"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

swiftc -swift-version 5 -parse-as-library \
  -target arm64-apple-macosx14.0 \
  -framework AppKit -framework Charts -framework SwiftUI \
  -framework WebKit -framework Security \
  "$ROOT/src/JPortalMac.swift" \
  -o "$CONTENTS/MacOS/JPortalMac"

cp "$ROOT/macOS/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/LICENSE" "$CONTENTS/Resources/LICENSE-GPL-3.0.txt"
cp "$ROOT/NOTICE.md" "$CONTENTS/Resources/NOTICE.txt"
cp "$ROOT/README.md" "$CONTENTS/Resources/README.txt"
codesign --force --deep --sign - "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ROOT/dist/JPortal-Mac.zip"

printf 'Built %s\n' "$ROOT/dist/JPortal-Mac.zip"
