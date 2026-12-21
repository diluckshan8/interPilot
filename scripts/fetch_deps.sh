#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR_DIR="$ROOT_DIR/Vendor"
CACHE_DIR="$VENDOR_DIR/cache"
MODELS_DIR="$VENDOR_DIR/models"
SHERPA_DIR="$VENDOR_DIR/sherpa-onnx"
LLAMA_DIR="$VENDOR_DIR/llama"
WHISPER_XCF="$VENDOR_DIR/whisper.xcframework"
CSHERPA_HEADER_DIR="$ROOT_DIR/Sources/CSherpaOnnx/include/sherpa-onnx/c-api"

LIBS_ONLY=0
if [[ "${1:-}" == "--libs-only" ]]; then
  LIBS_ONLY=1
fi

mkdir -p "$CACHE_DIR" "$MODELS_DIR" "$SHERPA_DIR" "$LLAMA_DIR" "$CSHERPA_HEADER_DIR"

verify_sha256() {
  local file="$1"
  local expected="$2"
  local actual
  actual="$(shasum -a 256 "$file" | awk '{print $1}')"
  if [[ "$actual" != "$expected" ]]; then
    echo "ERROR: SHA-256 mismatch for $(basename "$file")" >&2
    echo "  Expected: $expected" >&2
    echo "  Actual:   $actual" >&2
    rm -f "$file"
    exit 1
  fi
  echo "  [OK] SHA-256 verified: $(basename "$file")"
}

download_and_verify() {
  local filename="$1"
  local url="$2"
  local sha256="$3"
  local dest="$CACHE_DIR/$filename"

  if [[ -f "$dest" ]]; then
    local existing
    existing="$(shasum -a 256 "$dest" | awk '{print $1}')"
    if [[ "$existing" == "$sha256" ]]; then
      echo "[CACHED] $filename (SHA-256 verified)"
      return 0
    fi
    echo "[REFRESH] Cached $filename hash mismatch; re-downloading..."
    rm -f "$dest"
  fi

  echo "[DOWNLOAD] $filename"
  local tmp="$dest.part"
  rm -f "$tmp"
  curl -fL --retry 3 --retry-delay 2 --progress-bar -o "$tmp" "$url"
  verify_sha256 "$tmp" "$sha256"
  mv "$tmp" "$dest"
}

# 1. sherpa-onnx C API (arm64 macOS dylibs + headers)
SHERPA_TAR="sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib.tar.bz2"
SHERPA_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/${SHERPA_TAR}"
SHERPA_SHA="2862e2cbd00c5a94e1a939b48f56b9d15f3a7361535e63deb92937d1928539b5"
download_and_verify "$SHERPA_TAR" "$SHERPA_URL" "$SHERPA_SHA"

if [[ ! -f "$SHERPA_DIR/lib/libsherpa-onnx-c-api.dylib" ]]; then
  echo "[EXTRACT] sherpa-onnx libs..."
  TMP_SHERPA="$(mktemp -d)"
  trap 'rm -rf "$TMP_SHERPA"' EXIT
  tar -xjf "$CACHE_DIR/$SHERPA_TAR" -C "$TMP_SHERPA"
  EXTRACTED_ROOT="$(find "$TMP_SHERPA" -maxdepth 1 -mindepth 1 -type d | head -n 1)"
  rm -rf "$SHERPA_DIR/lib"
  cp -a "$EXTRACTED_ROOT/lib" "$SHERPA_DIR/lib"
  rm -rf "$TMP_SHERPA"
  trap - EXIT
fi

SHERPA_HEADER_NAME="sherpa-onnx-v2.0.4-c-api.h"
SHERPA_HEADER_URL="https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.4/sherpa-onnx/c-api/c-api.h"
SHERPA_HEADER_SHA="584fab7e0a2e5efc2655fcf181f5949bf2fb506fbec0994c042cdf57b3ed277b"
download_and_verify "$SHERPA_HEADER_NAME" "$SHERPA_HEADER_URL" "$SHERPA_HEADER_SHA"
mkdir -p "$SHERPA_DIR/include/sherpa-onnx/c-api" "$CSHERPA_HEADER_DIR"
cp -f "$CACHE_DIR/$SHERPA_HEADER_NAME" "$SHERPA_DIR/include/sherpa-onnx/c-api/c-api.h"
cp -f "$CACHE_DIR/$SHERPA_HEADER_NAME" "$CSHERPA_HEADER_DIR/c-api.h"

# 2. whisper.cpp Metal + CoreML XCFramework
WHISPER_ZIP="whisper-b5907-xcframework.zip"
WHISPER_URL="https://github.com/ggml-org/whisper.cpp/releases/download/b5907/${WHISPER_ZIP}"
WHISPER_SHA="2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"
download_and_verify "$WHISPER_ZIP" "$WHISPER_URL" "$WHISPER_SHA"

if [[ ! -d "$WHISPER_XCF" ]]; then
  echo "[EXTRACT] whisper.xcframework..."
  TMP_WHISPER="$(mktemp -d)"
  trap 'rm -rf "$TMP_WHISPER"' EXIT
  unzip -q "$CACHE_DIR/$WHISPER_ZIP" -d "$TMP_WHISPER"
  FOUND_XCF="$(find "$TMP_WHISPER" -type d -name "whisper.xcframework" | head -n 1)"
  if [[ -z "$FOUND_XCF" ]]; then
    echo "ERROR: Could not locate whisper.xcframework in archive." >&2
    exit 1
  fi
  rm -rf "$WHISPER_XCF"
  mv "$FOUND_XCF" "$WHISPER_XCF"
  rm -rf "$TMP_WHISPER"
  trap - EXIT
fi

# 3. Silero VAD ONNX model
SILERO_NAME="silero_vad.onnx"
SILERO_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx"
SILERO_SHA="9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6"
download_and_verify "$SILERO_NAME" "$SILERO_URL" "$SILERO_SHA"
cp -f "$CACHE_DIR/$SILERO_NAME" "$MODELS_DIR/$SILERO_NAME"

# 4. WeSpeaker English Speaker Verification ONNX model (CAM++)
WESPEAKER_NAME="wespeaker_en_voxceleb_CAM++.onnx"
WESPEAKER_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/wespeaker_en_voxceleb_CAM%2B%2B.onnx"
WESPEAKER_SHA="00eddc01af58afef93d870df1138e41711619b4b7c1c505b48106ee003daa833"
download_and_verify "$WESPEAKER_NAME" "$WESPEAKER_URL" "$WESPEAKER_SHA"
cp -f "$CACHE_DIR/$WESPEAKER_NAME" "$MODELS_DIR/$WESPEAKER_NAME"

if [[ "$LIBS_ONLY" -eq 1 ]]; then
  echo "Done (--libs-only): libraries and ONNX models ready in $VENDOR_DIR"
  exit 0
fi

# 5. llama.cpp arm64 Metal server & dylibs
LLAMA_TAR="llama-b13566-bin-macos-arm64.tar.gz"
LLAMA_URL="https://github.com/ggml-org/llama.cpp/releases/download/b13566/${LLAMA_TAR}"
LLAMA_SHA="da35a53d9e46c8fe97768f6ef28c683664a3613f2beed9f64d9ee2bccfc7ad98"
download_and_verify "$LLAMA_TAR" "$LLAMA_URL" "$LLAMA_SHA"

if [[ ! -x "$LLAMA_DIR/llama-server" ]]; then
  echo "[EXTRACT] llama-server and Metal libraries..."
  TMP_LLAMA="$(mktemp -d)"
  trap 'rm -rf "$TMP_LLAMA"' EXIT
  tar -xzf "$CACHE_DIR/$LLAMA_TAR" -C "$TMP_LLAMA"
  SERVER_BIN="$(find "$TMP_LLAMA" -type f -name "llama-server" | head -n 1)"
  if [[ -z "$SERVER_BIN" ]]; then
    echo "ERROR: llama-server not found in archive." >&2
    exit 1
  fi
  BIN_DIR="$(dirname "$SERVER_BIN")"
  rm -rf "$LLAMA_DIR"
  mkdir -p "$LLAMA_DIR"
  cp -a "$BIN_DIR/llama-server" "$LLAMA_DIR/"
  find "$BIN_DIR" -maxdepth 1 \( -name "lib*.dylib*" -o -name "*.metal" \) -exec cp -a {} "$LLAMA_DIR/" \;
  chmod +x "$LLAMA_DIR/llama-server"
  rm -rf "$TMP_LLAMA"
  trap - EXIT
fi

# 6. Whisper English quantized models (base + tiny for instant Settings toggle)
WHISPER_BASE="ggml-base.en-q5_1.bin"
WHISPER_BASE_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/${WHISPER_BASE}"
WHISPER_BASE_SHA="4baf70dd0d7c4247ba2b81fafd9c01005ac77c2f9ef064e00dcf195d0e2fdd2f"
download_and_verify "$WHISPER_BASE" "$WHISPER_BASE_URL" "$WHISPER_BASE_SHA"
cp -f "$CACHE_DIR/$WHISPER_BASE" "$MODELS_DIR/$WHISPER_BASE"

WHISPER_TINY="ggml-tiny.en-q5_1.bin"
WHISPER_TINY_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/${WHISPER_TINY}"
WHISPER_TINY_SHA="c77c5766f1cef09b6b7d47f21b546cbddd4157886b3b5d6d4f709e91e66c7c2b"
download_and_verify "$WHISPER_TINY" "$WHISPER_TINY_URL" "$WHISPER_TINY_SHA"
cp -f "$CACHE_DIR/$WHISPER_TINY" "$MODELS_DIR/$WHISPER_TINY"

WHISPER_SMALL="ggml-small-q5_1.bin"
WHISPER_SMALL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/${WHISPER_SMALL}"
WHISPER_SMALL_SHA="ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
download_and_verify "$WHISPER_SMALL" "$WHISPER_SMALL_URL" "$WHISPER_SMALL_SHA"
cp -f "$CACHE_DIR/$WHISPER_SMALL" "$MODELS_DIR/$WHISPER_SMALL"

# 7. Qwen2.5-Coder-1.5B-Instruct Q4_K_M GGUF
QWEN_GGUF="qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"
QWEN_URL="https://huggingface.co/Qwen/Qwen2.5-Coder-1.5B-Instruct-GGUF/resolve/main/${QWEN_GGUF}"
QWEN_SHA="cc324af070c2ecbfd324a30884d2f951a7ff756aba85cb811a6ec436933bb046"
download_and_verify "$QWEN_GGUF" "$QWEN_URL" "$QWEN_SHA"
cp -f "$CACHE_DIR/$QWEN_GGUF" "$MODELS_DIR/$QWEN_GGUF"

echo "Done (full): all dependencies and model weights verified in $VENDOR_DIR"
