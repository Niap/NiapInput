#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_APP="$ROOT_DIR/build/NiapInput.app"
CONTENTS="$BUILD_APP/Contents"
MACOS_DIR="$CONTENTS/MacOS"
FRAMEWORKS_DIR="$CONTENTS/Frameworks"
RESOURCES_DIR="$CONTENTS/Resources"
RIME_DATA_DIR="$RESOURCES_DIR/rime_data"
RUNTIME_DIR="$RESOURCES_DIR/runtime"
MODELS_DIR="$RESOURCES_DIR/models"

echo "==> [1/6] Building NiapInput (release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/NiapInput"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Built binary not found at $BIN_PATH"
    exit 1
fi

echo "==> [2/6] Assembling NiapInput.app bundle structure..."
rm -rf "$BUILD_APP"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$RESOURCES_DIR" "$RIME_DATA_DIR" "$RUNTIME_DIR/lib" "$MODELS_DIR"

cp "$BIN_PATH" "$MACOS_DIR/NiapInput"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS/Info.plist"
cp -R "$ROOT_DIR/Resources/en.lproj" "$RESOURCES_DIR/"
cp -R "$ROOT_DIR/Resources/zh-Hans.lproj" "$RESOURCES_DIR/"

# Generate menu bar template icon
swift "$ROOT_DIR/scripts/generate_icon.swift" "$RESOURCES_DIR/NiapIcon.tiff"

echo "==> [3/6] Bundling librime & plugins..."
cp "$ROOT_DIR/vendor/librime/dist/lib/librime.1.19.0.dylib" "$FRAMEWORKS_DIR/"
ln -sf "librime.1.19.0.dylib" "$FRAMEWORKS_DIR/librime.1.dylib"
cp -R "$ROOT_DIR/vendor/librime/dist/lib/rime-plugins" "$FRAMEWORKS_DIR/"

# Ensure executable resolves librime from inside the bundle
install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_DIR/NiapInput" 2>/dev/null || true

echo "==> [4/6] Preparing & pre-building rime-ice (雾凇拼音) data..."
# Copy only required rime-ice runtime files (skip .git and double_pinyin extras not needed)
cp "$ROOT_DIR/vendor/rime-ice/default.yaml" "$RIME_DATA_DIR/"
cp "$ROOT_DIR/vendor/rime-ice/rime_ice.schema.yaml" "$RIME_DATA_DIR/"
cp "$ROOT_DIR/vendor/rime-ice/rime_ice.dict.yaml" "$RIME_DATA_DIR/"
cp "$ROOT_DIR/vendor/rime-ice/melt_eng.schema.yaml" "$RIME_DATA_DIR/"
cp "$ROOT_DIR/vendor/rime-ice/melt_eng.dict.yaml" "$RIME_DATA_DIR/"
cp "$ROOT_DIR/vendor/rime-ice/radical_pinyin.schema.yaml" "$RIME_DATA_DIR/" 2>/dev/null || true
cp "$ROOT_DIR/vendor/rime-ice/radical_pinyin.dict.yaml" "$RIME_DATA_DIR/" 2>/dev/null || true
cp "$ROOT_DIR/vendor/rime-ice/custom_phrase.txt" "$RIME_DATA_DIR/"
cp "$ROOT_DIR/vendor/rime-ice/rime.lua" "$RIME_DATA_DIR/" 2>/dev/null || true
cp "$ROOT_DIR/vendor/rime-ice/symbols_v.yaml" "$RIME_DATA_DIR/" 2>/dev/null || true
cp "$ROOT_DIR/vendor/rime-ice/symbols_caps_v.yaml" "$RIME_DATA_DIR/" 2>/dev/null || true
cp -R "$ROOT_DIR/vendor/rime-ice/cn_dicts" "$RIME_DATA_DIR/"
cp -R "$ROOT_DIR/vendor/rime-ice/en_dicts" "$RIME_DATA_DIR/"
cp -R "$ROOT_DIR/vendor/rime-ice/opencc" "$RIME_DATA_DIR/"
cp -R "$ROOT_DIR/vendor/rime-ice/lua" "$RIME_DATA_DIR/"
cp "$ROOT_DIR/Resources/rime_custom/default.custom.yaml" "$RIME_DATA_DIR/"

# Pre-compile rime-ice schemas & dictionaries into RIME_DATA_DIR/build so cold start is instant!
DYLD_LIBRARY_PATH="$ROOT_DIR/vendor/librime/dist/lib" \
    "$ROOT_DIR/vendor/librime/dist/bin/rime_deployer" \
    --build "$RIME_DATA_DIR" "$RIME_DATA_DIR" "$RIME_DATA_DIR/build"

echo "==> [5/6] Bundling llama-server runtime & Hy-MT3 1.8B model..."
LLAMA_SRC="$(which llama-server)"
LLAMA_REAL="$(readlink -f "$LLAMA_SRC" 2>/dev/null || python3 -c "import os; print(os.path.realpath('$LLAMA_SRC'))")"
LLAMA_PREFIX="$(cd "$(dirname "$LLAMA_REAL")/.." && pwd)"

cp "$LLAMA_REAL" "$RUNTIME_DIR/llama-server"
chmod +x "$RUNTIME_DIR/llama-server"

# Copy llama.cpp dylibs
for dylib in "$LLAMA_PREFIX"/lib/lib*.dylib; do
    if [[ -f "$dylib" ]]; then
        cp -P "$dylib" "$RUNTIME_DIR/lib/" 2>/dev/null || cp "$dylib" "$RUNTIME_DIR/lib/"
    fi
done

# Copy openssl dylibs if referenced by llama-server
for dep in $(otool -L "$RUNTIME_DIR/llama-server" | awk '/\/opt\/homebrew/ {print $1}'); do
    base="$(basename "$dep")"
    if [[ -f "$dep" && ! -f "$RUNTIME_DIR/lib/$base" ]]; then
        cp "$dep" "$RUNTIME_DIR/lib/$base"
        chmod +w "$RUNTIME_DIR/lib/$base"
    fi
    install_name_tool -change "$dep" "@executable_path/lib/$base" "$RUNTIME_DIR/llama-server" 2>/dev/null || true
done
install_name_tool -add_rpath "@executable_path/lib" "$RUNTIME_DIR/llama-server" 2>/dev/null || true

# Fix inter-dylib openssl references inside runtime/lib
if [[ -f "$RUNTIME_DIR/lib/libssl.3.dylib" && -f "$RUNTIME_DIR/lib/libcrypto.3.dylib" ]]; then
    for dep in $(otool -L "$RUNTIME_DIR/lib/libssl.3.dylib" | awk '/libcrypto/ {print $1}'); do
        install_name_tool -change "$dep" "@loader_path/libcrypto.3.dylib" "$RUNTIME_DIR/lib/libssl.3.dylib" 2>/dev/null || true
    done
fi

# Bundle Hy-MT3 model using APFS copy-on-write clone (-c) so it's a real file in bundle with 0 extra disk cost
MODEL_SRC="$ROOT_DIR/models/Hy-MT3-1.8B-Q4_K_M.gguf"
if [[ -f "$MODEL_SRC" ]]; then
    cp -c "$MODEL_SRC" "$MODELS_DIR/Hy-MT3-1.8B-Q4_K_M.gguf" 2>/dev/null || cp "$MODEL_SRC" "$MODELS_DIR/Hy-MT3-1.8B-Q4_K_M.gguf"
    echo "Bundled model: $MODELS_DIR/Hy-MT3-1.8B-Q4_K_M.gguf"
else
    echo "WARNING: Model not yet found at $MODEL_SRC (will fallback at runtime once downloaded)"
fi

echo "==> [6/6] Ad-hoc signing NiapInput.app..."
# Sign dylibs and helper binaries first, then main bundle
find "$FRAMEWORKS_DIR" "$RUNTIME_DIR" -type f \( -name "*.dylib" -o -name "llama-server" \) -exec codesign --force --sign - {} \;
codesign --force --deep --sign - "$BUILD_APP"

echo "✅ Build complete: $BUILD_APP"
du -sh "$BUILD_APP"
