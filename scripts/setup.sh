#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RIME_VER="1.19.0"

echo "==> [1/3] Downloading librime ${RIME_VER} (macOS universal)..."
if [[ ! -f "$ROOT_DIR/vendor/librime/dist/lib/librime.${RIME_VER}.dylib" ]]; then
    mkdir -p "$ROOT_DIR/vendor/librime"
    curl -fL "https://github.com/rime/librime/releases/download/${RIME_VER}/rime-${RIME_VER}-macOS-universal.tar.bz2" -o /tmp/niap_librime.tar.bz2
    tar -xjf /tmp/niap_librime.tar.bz2 -C "$ROOT_DIR/vendor/librime"
    rm -f /tmp/niap_librime.tar.bz2
else
    echo "    Already present, skipping."
fi

echo "==> [2/3] Cloning rime-ice (雾凇拼音)..."
if [[ ! -f "$ROOT_DIR/vendor/rime-ice/rime_ice.schema.yaml" ]]; then
    mkdir -p "$ROOT_DIR/vendor"
    git clone --depth 1 https://github.com/iDvel/rime-ice.git "$ROOT_DIR/vendor/rime-ice"
else
    echo "    Already present, skipping."
fi

echo "==> [3/3] Downloading Tencent Hy-MT3-1.8B-Q4_K_M.gguf (~1.25 GB)..."
mkdir -p "$ROOT_DIR/models"
MODEL_FILE="$ROOT_DIR/models/Hy-MT3-1.8B-Q4_K_M.gguf"
if [[ ! -f "$MODEL_FILE" ]]; then
    # Use ModelScope by default if reachable, fallback to HuggingFace
    if [[ "${USE_HUGGINGFACE:-0}" == "1" ]]; then
        URL="https://huggingface.co/tencent/Hy-MT3-1.8B-GGUF/resolve/main/Hy-MT3-1.8B-Q4_K_M.gguf"
    else
        URL="https://modelscope.cn/api/v1/models/Tencent-Hunyuan/Hy-MT3-1.8B-GGUF/repo?Revision=master&FilePath=Hy-MT3-1.8B-Q4_K_M.gguf"
    fi
    curl -fL -C - --progress-bar "$URL" -o "$MODEL_FILE"
else
    echo "    Already present, skipping."
fi

echo "==> Checking llama-server (Homebrew llama.cpp)..."
if ! command -v llama-server >/dev/null 2>&1; then
    echo "    llama-server not found. Please install via: brew install llama.cpp"
    exit 1
fi

echo "✅ Setup complete! Next run:"
echo "   ./scripts/build.sh && ./scripts/install.sh"
