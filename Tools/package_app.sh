#!/bin/sh
# Build miHoYoLauncher and assemble a self-contained macOS .app bundle.
# Usage: Tools/package_app.sh
# Optional environment variables:
#   SIGN_IDENTITY   codesign identity (default: "-" ad-hoc signature)
#   OUT_DIR         output directory (default: <project>/dist)

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

PRODUCT="miHoYoLauncher"
APP_NAME="米哈游启动器 macOS 版"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
APP="$OUT_DIR/$APP_NAME.app"
PLIST_BUDDY="/usr/libexec/PlistBuddy"

echo "==> Building $PRODUCT (release)"
swift build -c release --disable-automatic-resolution --product "$PRODUCT"

BIN_DIR=$(swift build -c release --disable-automatic-resolution --show-bin-path)
if [ ! -f "$BIN_DIR/$PRODUCT" ]; then
    echo "error: build product not found: $BIN_DIR/$PRODUCT" >&2
    exit 1
fi

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

ditto "$BIN_DIR/$PRODUCT" "$APP/Contents/MacOS/$PRODUCT"
chmod +x "$APP/Contents/MacOS/$PRODUCT"

# SwiftPM resource bundles (UI assets, bundled service, PlayTools, ...)
for bundle in "$BIN_DIR"/*.bundle; do
    [ -d "$bundle" ] || continue
    ditto "$bundle" "$APP/Contents/Resources/$(basename "$bundle")"
done

cp "$ROOT/Sources/mhy/Info.plist" "$APP/Contents/Info.plist"
"$PLIST_BUDDY" -c "Delete :CFBundleExecutable" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
"$PLIST_BUDDY" -c "Add :CFBundleExecutable string $PRODUCT" "$APP/Contents/Info.plist"

# Optional app icon from the launcher artwork.
ICON_SOURCE="$ROOT/Sources/mhy/Assets/launcher.png"
if [ -f "$ICON_SOURCE" ]; then
    ICONSET="$OUT_DIR/AppIcon.iconset"
    rm -rf "$ICONSET"
    mkdir -p "$ICONSET"
    for size in 16 32 128 256; do
        sips -z "$size" "$size" "$ICON_SOURCE" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
        double=$((size * 2))
        sips -z "$double" "$double" "$ICON_SOURCE" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
    rm -rf "$ICONSET"
    "$PLIST_BUDDY" -c "Delete :CFBundleIconFile" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
    "$PLIST_BUDDY" -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi

echo "==> Signing ($SIGN_IDENTITY)"
if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --deep --sign - "$APP"
else
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi

echo "==> Done: $APP"
