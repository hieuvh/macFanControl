#!/bin/bash

# Exit immediately if any command fails.
set -euo pipefail
shopt -s nullglob

APP_NAME="macFanControl"
APP_EXECUTABLE="macFanControl"
HELPER_EXECUTABLE="smc-helper"
BUILD_CONFIG="${BUILD_CONFIG:-release}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:-}"

if [ "$BUILD_CONFIG" = "debug" ]; then
    SWIFT_OPT_FLAGS="${SWIFT_OPT_FLAGS:--Onone -g -DDEBUG}"
    STRIP_BINARIES="${STRIP_BINARIES:-0}"
else
    SWIFT_OPT_FLAGS="${SWIFT_OPT_FLAGS:--O -whole-module-optimization -DRELEASE}"
    STRIP_BINARIES="${STRIP_BINARIES:-1}"
fi

# Resolve signing identity dynamically (never hardcode personal identities)
if [ "$SIGNING_IDENTITY" = "-" ]; then
    echo "Using ad-hoc signing."
else
    VALID_IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if [ -n "$SIGNING_IDENTITY" ] && ! printf '%s\n' "$VALID_IDENTITIES" | grep -qF -- "$SIGNING_IDENTITY"; then
        echo "Warning: Identity '$SIGNING_IDENTITY' not found."
        SIGNING_IDENTITY=""
    fi

    if [ -z "$SIGNING_IDENTITY" ]; then
        AVAILABLE_IDENTITY="$(printf '%s\n' "$VALID_IDENTITIES" | grep -E "Developer ID Application" | head -n 1 | awk -F'"' '{print $2}' || true)"
        if [ -z "$AVAILABLE_IDENTITY" ]; then
            AVAILABLE_IDENTITY="$(printf '%s\n' "$VALID_IDENTITIES" | grep -E "Apple Development" | head -n 1 | awk -F'"' '{print $2}' || true)"
        fi
        if [ -n "$AVAILABLE_IDENTITY" ]; then
            echo "Using available identity: $AVAILABLE_IDENTITY"
            SIGNING_IDENTITY="$AVAILABLE_IDENTITY"
        else
            echo "Falling back to ad-hoc signing."
            SIGNING_IDENTITY="-"
        fi
    fi
fi

APP_DIR="${APP_NAME}.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

BUILD_DIR="${BUILD_DIR:-.build}"
PRODUCTS_DIR="$BUILD_DIR/products"
MODULE_CACHE_DIR="${MODULE_CACHE_DIR:-$BUILD_DIR/module-cache}"

MACOS_DEPLOYMENT_TARGET="${MACOS_DEPLOYMENT_TARGET:-13.0}"
ARCHS="${ARCHS:-arm64}"
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"

HELPER_SOURCES=(
    Core/SMC.swift
    Helper/main.swift
)

APP_SOURCES=(
    Core/*.swift
    Models/*.swift
    ViewModels/*.swift
    Views/*.swift
    App/FanControlApp.swift
)

export MACOSX_DEPLOYMENT_TARGET="$MACOS_DEPLOYMENT_TARGET"
export CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR"

create_universal_binary() {
    local output="$1"
    shift

    if [ "$#" -eq 1 ]; then
        cp "$1" "$output"
    else
        lipo -create "$@" -output "$output"
    fi

    chmod +x "$output"
}

echo "=== Building Fan Control App Bundle ($BUILD_CONFIG) ==="
echo "Deployment target: macOS $MACOS_DEPLOYMENT_TARGET"
echo "Architectures: $ARCHS"

rm -rf "$APP_DIR" "$PRODUCTS_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$PRODUCTS_DIR" "$MODULE_CACHE_DIR"

app_slices=()
helper_slices=()

for arch in $ARCHS; do
    target="${arch}-apple-macosx${MACOS_DEPLOYMENT_TARGET}"
    arch_dir="$PRODUCTS_DIR/$arch"
    helper_output="$arch_dir/$HELPER_EXECUTABLE"
    app_output="$arch_dir/$APP_EXECUTABLE"

    mkdir -p "$arch_dir"

    echo "Compiling $HELPER_EXECUTABLE and $APP_EXECUTABLE in parallel for $arch ($SWIFT_OPT_FLAGS)..."
    # shellcheck disable=SC2086
    swiftc \
        $SWIFT_OPT_FLAGS \
        -Xlinker -dead_strip \
        -Xlinker -dead_strip_dylibs \
        -target "$target" \
        -sdk "$SDK_PATH" \
        -o "$helper_output" \
        -framework IOKit \
        "${HELPER_SOURCES[@]}" &
    helper_pid=$!

    # shellcheck disable=SC2086
    swiftc \
        $SWIFT_OPT_FLAGS \
        -Xlinker -dead_strip \
        -Xlinker -dead_strip_dylibs \
        -parse-as-library \
        -target "$target" \
        -sdk "$SDK_PATH" \
        -o "$app_output" \
        -framework AppKit \
        -framework SwiftUI \
        -framework Charts \
        -framework IOKit \
        -framework ServiceManagement \
        -framework UserNotifications \
        "${APP_SOURCES[@]}" &
    app_pid=$!

    wait "$helper_pid"
    wait "$app_pid"

    helper_slices+=("$helper_output")
    app_slices+=("$app_output")
done

echo "Creating app bundle binaries..."
create_universal_binary "$MACOS_DIR/$HELPER_EXECUTABLE" "${helper_slices[@]}"
create_universal_binary "$MACOS_DIR/$APP_EXECUTABLE" "${app_slices[@]}"

if [ "$STRIP_BINARIES" = "1" ]; then
    echo "Stripping release binaries..."
    strip -x "$MACOS_DIR/$HELPER_EXECUTABLE"
    strip -x "$MACOS_DIR/$APP_EXECUTABLE"
fi

echo "Writing Info.plist..."
cat <<EOF > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$APP_EXECUTABLE</string>
    <key>CFBundleIdentifier</key>
    <string>com.utility.macfancontrol</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MACOS_DEPLOYMENT_TARGET</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon.icns</string>
    <key>LSUIElement</key>
    <true/>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>com.utility.macfancontrol</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>macfancontrol</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

if [ -f "app_icon.png" ]; then
    cached_icns="$BUILD_DIR/AppIcon.icns"
    if [ ! -f "$cached_icns" ] || [ "app_icon.png" -nt "$cached_icns" ]; then
        echo "Creating AppIcon.icns..."
        iconset_dir="$BUILD_DIR/AppIcon.iconset"
        rm -rf "$iconset_dir"
        mkdir -p "$iconset_dir"

        sips -s format png -z 16 16 app_icon.png --out "$iconset_dir/icon_16x16.png" >/dev/null
        sips -s format png -z 32 32 app_icon.png --out "$iconset_dir/icon_16x16@2x.png" >/dev/null
        sips -s format png -z 32 32 app_icon.png --out "$iconset_dir/icon_32x32.png" >/dev/null
        sips -s format png -z 64 64 app_icon.png --out "$iconset_dir/icon_32x32@2x.png" >/dev/null
        sips -s format png -z 128 128 app_icon.png --out "$iconset_dir/icon_128x128.png" >/dev/null
        sips -s format png -z 256 256 app_icon.png --out "$iconset_dir/icon_128x128@2x.png" >/dev/null
        sips -s format png -z 256 256 app_icon.png --out "$iconset_dir/icon_256x256.png" >/dev/null
        sips -s format png -z 512 512 app_icon.png --out "$iconset_dir/icon_256x256@2x.png" >/dev/null
        sips -s format png -z 512 512 app_icon.png --out "$iconset_dir/icon_512x512.png" >/dev/null
        sips -s format png -z 1024 1024 app_icon.png --out "$iconset_dir/icon_512x512@2x.png" >/dev/null

        if ! iconutil -c icns "$iconset_dir" -o "$cached_icns"; then
            echo "Warning: unable to create AppIcon.icns. App bundle will use the default generic icon."
            rm -f "$cached_icns"
        fi
    else
        echo "Using cached AppIcon.icns..."
    fi

    if [ -f "$cached_icns" ]; then
        cp "$cached_icns" "$RESOURCES_DIR/AppIcon.icns"
    fi
else
    echo "Warning: app_icon.png not found. App bundle will have default generic icon."
fi

echo "$APP_EXECUTABLE architectures: $(lipo -archs "$MACOS_DIR/$APP_EXECUTABLE")"
echo "$HELPER_EXECUTABLE architectures: $(lipo -archs "$MACOS_DIR/$HELPER_EXECUTABLE")"
echo "$APP_EXECUTABLE deployment targets:"
vtool -show-build "$MACOS_DIR/$APP_EXECUTABLE" | grep "minos"
echo "$HELPER_EXECUTABLE deployment targets:"
vtool -show-build "$MACOS_DIR/$HELPER_EXECUTABLE" | grep "minos"

# 7. Codesign app bundle and binaries
echo "Codesigning app and binaries..."
CODESIGN_ARGS=(--force --sign "$SIGNING_IDENTITY")
if [ "$SIGNING_IDENTITY" != "-" ]; then
    CODESIGN_ARGS+=(--options runtime)
fi

codesign "${CODESIGN_ARGS[@]}" "$MACOS_DIR/$HELPER_EXECUTABLE"
codesign "${CODESIGN_ARGS[@]}" "$MACOS_DIR/$APP_EXECUTABLE"
codesign "${CODESIGN_ARGS[@]}" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

# 8. Package app bundle as ZIP
echo "Packaging to ZIP..."
rm -f "macFanControl.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "macFanControl.zip"

echo "=== Build and Packaging Complete: 'macFanControl.zip' created successfully ==="
