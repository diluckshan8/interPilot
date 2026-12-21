#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="interPilot"
BUILD_DIR="$ROOT_DIR/build"
BUNDLE_DIR="$BUILD_DIR/${APP_NAME}.app"
CONTENTS_DIR="$BUNDLE_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
MODELS_OUT_DIR="$RESOURCES_DIR/Models"
DMG_PATH="$BUILD_DIR/${APP_NAME}-arm64.dmg"

ASSETS_DIR="$ROOT_DIR/assets"
VENDOR_DIR="$ROOT_DIR/Vendor"
SHERPA_LIB_DIR="$VENDOR_DIR/sherpa-onnx/lib"
WHISPER_FW_SRC="$(find "$VENDOR_DIR/whisper.xcframework" -maxdepth 2 -type d -name "whisper.framework" | grep "macos" | head -n 1 || true)"
LLAMA_DIR="$VENDOR_DIR/llama"
MODELS_SRC_DIR="$VENDOR_DIR/models"

echo "=== Step 1/5: Fetch & SHA-256 verify dependencies and model weights ==="
"$ROOT_DIR/scripts/fetch_deps.sh"

WHISPER_FW_SRC="$(find "$VENDOR_DIR/whisper.xcframework" -maxdepth 2 -type d -name "whisper.framework" | grep "macos" | head -n 1 || true)"
if [[ -z "$WHISPER_FW_SRC" ]]; then
  echo "ERROR: macOS whisper.framework not found inside Vendor/whisper.xcframework" >&2
  exit 1
fi

echo "=== Step 2/5: Generate custom AppIcon.icns & DMG installer artwork ==="
swift "$ROOT_DIR/scripts/generate_assets.swift" "$ASSETS_DIR"

echo "=== Step 3/5: Compile Release arm64 binary ==="
cd "$ROOT_DIR"
swift build -c release --arch arm64
BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)/${APP_NAME}"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "ERROR: Compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "=== Step 4/5: Assemble self-contained ${APP_NAME}.app bundle ==="
pkill -f "${APP_NAME}.app/Contents/Resources/Models/llama-server" >/dev/null 2>&1 || true
pkill -x "$APP_NAME" >/dev/null 2>&1 || true
sleep 0.3
rm -rf "$BUNDLE_DIR"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$MODELS_OUT_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$ASSETS_DIR/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"

# Remove dev-machine Vendor rpath from shipped executable
if otool -l "$MACOS_DIR/$APP_NAME" | grep -q "$SHERPA_LIB_DIR"; then
  install_name_tool -delete_rpath "$SHERPA_LIB_DIR" "$MACOS_DIR/$APP_NAME" || true
fi

# Bundle sherpa-onnx + onnxruntime dylibs
cp -a "$SHERPA_LIB_DIR"/*.dylib "$FRAMEWORKS_DIR/"
for dylib in "$FRAMEWORKS_DIR"/*.dylib; do
  if [[ -f "$dylib" && ! -L "$dylib" ]]; then
    install_name_tool -add_rpath "@loader_path" "$dylib" 2>/dev/null || true
  fi
done

# Bundle whisper.framework (universal Metal + CoreML)
cp -a "$WHISPER_FW_SRC" "$FRAMEWORKS_DIR/"

# Bundle llama-server, its Metal/GGML dylibs, and all model weights in Contents/Resources/Models/
cp -a "$LLAMA_DIR/llama-server" "$MODELS_OUT_DIR/"
chmod +x "$MODELS_OUT_DIR/llama-server"
find "$LLAMA_DIR" -maxdepth 1 \( -name "lib*.dylib*" -o -name "*.metal" \) -exec cp -a {} "$MODELS_OUT_DIR/" \;
install_name_tool -add_rpath "@executable_path" "$MODELS_OUT_DIR/llama-server" 2>/dev/null || true

for model_file in \
  "qwen2.5-coder-1.5b-instruct-q4_k_m.gguf" \
  "ggml-small-q5_1.bin" \
  "ggml-base.en-q5_1.bin" \
  "ggml-tiny.en-q5_1.bin" \
  "silero_vad.onnx" \
  "wespeaker_en_voxceleb_CAM++.onnx"; do
  if [[ ! -f "$MODELS_SRC_DIR/$model_file" ]]; then
    echo "ERROR: Required model missing: $MODELS_SRC_DIR/$model_file" >&2
    exit 1
  fi
  cp -f "$MODELS_SRC_DIR/$model_file" "$MODELS_OUT_DIR/$model_file"
done

# Determine code-signing identity (env override -> persistent local cert -> ad-hoc)
SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q '"interPilot Local Dev"'; then
    SIGN_IDENTITY="interPilot Local Dev"
  else
    SIGN_IDENTITY="-"
  fi
fi
echo "Signing with identity: $SIGN_IDENTITY"

# Sign inner dylibs, frameworks, llama-server, then outer bundle
find "$FRAMEWORKS_DIR" -maxdepth 1 -type f -name "*.dylib" -exec codesign --force --sign "$SIGN_IDENTITY" {} \;
codesign --force --sign "$SIGN_IDENTITY" "$FRAMEWORKS_DIR/whisper.framework"
find "$MODELS_OUT_DIR" -maxdepth 1 -type f -name "*.dylib" -exec codesign --force --sign "$SIGN_IDENTITY" {} \;
codesign --force --sign "$SIGN_IDENTITY" --entitlements "$ROOT_DIR/Entitlements.plist" "$MODELS_OUT_DIR/llama-server"
codesign --force --sign "$SIGN_IDENTITY" --entitlements "$ROOT_DIR/Entitlements.plist" "$BUNDLE_DIR"

echo "Verifying bundle signature and linkage..."
codesign --verify --deep --strict "$BUNDLE_DIR"
if otool -L "$MACOS_DIR/$APP_NAME" | tail -n +2 | grep -q "/Users/"; then
  echo "ERROR: Hardcoded /Users/ library reference detected in $MACOS_DIR/$APP_NAME" >&2
  otool -L "$MACOS_DIR/$APP_NAME" >&2
  exit 1
fi
echo "Testing bundled llama-server binary..."
"$MODELS_OUT_DIR/llama-server" --version

echo "=== Step 5/5: Package compressed installer DMG ==="
rm -f "$DMG_PATH"

if command -v create-dmg >/dev/null 2>&1; then
  create-dmg \
    --volname "$APP_NAME" \
    --background "$ASSETS_DIR/dmg_background.tiff" \
    --window-pos 200 120 \
    --window-size 660 420 \
    --icon-size 96 \
    --icon "${APP_NAME}.app" 180 210 \
    --hide-extension "${APP_NAME}.app" \
    --app-drop-link 480 210 \
    --no-internet-enable \
    "$DMG_PATH" \
    "$BUNDLE_DIR"
else
  echo "create-dmg not found; using native hdiutil fallback with custom background artwork..."
  STAGING_DIR="$(mktemp -d)"
  RW_DMG="$BUILD_DIR/${APP_NAME}-rw.dmg"
  MOUNT_DIR="/Volumes/${APP_NAME}"
  cleanup_dmg() {
    if mount | grep -q "$MOUNT_DIR"; then
      hdiutil detach "$MOUNT_DIR" -quiet || hdiutil detach "$MOUNT_DIR" -force -quiet || true
    fi
    rm -f "$RW_DMG"
    rm -rf "$STAGING_DIR"
  }
  trap cleanup_dmg EXIT

  cp -a "$BUNDLE_DIR" "$STAGING_DIR/"
  ln -s /Applications "$STAGING_DIR/Applications"
  mkdir -p "$STAGING_DIR/.background"
  cp "$ASSETS_DIR/dmg_background.tiff" "$STAGING_DIR/.background/dmg_background.tiff"

  APP_SIZE_MB="$(du -sm "$STAGING_DIR" | awk '{print $1}')"
  DMG_SIZE_MB="$((APP_SIZE_MB + 160))"

  rm -f "$RW_DMG"
  hdiutil create -srcfolder "$STAGING_DIR" -volname "$APP_NAME" -fs HFS+ -fsargs "-c c=64,a=16,e=16" -format UDRW -size "${DMG_SIZE_MB}m" "$RW_DMG" >/dev/null

  if [[ -d "$MOUNT_DIR" ]]; then
    hdiutil detach "$MOUNT_DIR" -force -quiet || true
  fi
  hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" -mountpoint "$MOUNT_DIR" >/dev/null

  # Apply Finder layout when GUI session is available (timeout-safe so headless builds never hang)
  if command -v osascript >/dev/null 2>&1; then
    osascript >/dev/null 2>&1 <<EOF || true
with timeout of 20 seconds
  tell application "Finder"
    tell disk "${APP_NAME}"
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set the bounds of container window to {200, 120, 860, 540}
      set viewOptions to the icon view options of container window
      set arrangement of viewOptions to not arranged
      set icon size of viewOptions to 96
      set background picture of viewOptions to file ".background:dmg_background.tiff"
      set position of item "${APP_NAME}.app" of container window to {180, 210}
      set position of item "Applications" of container window to {480, 210}
      close
      open
      update without registering applications
      delay 1
    end tell
  end tell
end timeout
EOF
  fi

  sync
  hdiutil detach "$MOUNT_DIR" -quiet || hdiutil detach "$MOUNT_DIR" -force -quiet
  hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" >/dev/null
  rm -f "$RW_DMG"
  rm -rf "$STAGING_DIR"
  trap - EXIT
fi

echo "Verifying DMG integrity..."
hdiutil verify "$DMG_PATH"
echo ""
echo "SUCCESS!"
echo "  App Bundle: $BUNDLE_DIR ($(du -sh "$BUNDLE_DIR" | awk '{print $1}'))"
echo "  Installer:  $DMG_PATH ($(du -sh "$DMG_PATH" | awk '{print $1}'))"
