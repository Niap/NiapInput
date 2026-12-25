#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_APP="$ROOT_DIR/build/NiapInput.app"
DEST_DIR="$HOME/Library/Input Methods"
DEST_APP="$DEST_DIR/NiapInput.app"

if [[ ! -d "$BUILD_APP" ]]; then
    echo "Error: $BUILD_APP not found. Run scripts/build.sh first."
    exit 1
fi

echo "==> Stopping existing NiapInput process (if running)..."
killall NiapInput 2>/dev/null || true
sleep 0.4

echo "==> Installing to $DEST_APP..."
mkdir -p "$DEST_DIR"
rm -rf "$DEST_APP"
# Use APFS copy-on-write clone (-cR) so installing doesn't double the 1.25GB model disk footprint
cp -cR "$BUILD_APP" "$DEST_APP" 2>/dev/null || cp -R "$BUILD_APP" "$DEST_APP"

echo "==> Registering & enabling NiapInput with macOS Text Input Services (TIS)..."
swift - <<'SWIFT'
import Carbon
import Foundation

let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Input Methods/NiapInput.app") as CFURL
let status = TISRegisterInputSource(url)
print("TISRegisterInputSource status: \(status) (0 = success)")

let filter = [kTISPropertyBundleID as String: "com.niap.inputmethod.NiapInput"] as CFDictionary
if let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] {
    // IMPORTANT: macOS requires enabling the parent Input Method BEFORE its Input Mode(s)
    let sorted = list.sorted { a, b in
        let idA = Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(a, kTISPropertyInputSourceID)).takeUnretainedValue() as String
        let idB = Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(b, kTISPropertyInputSourceID)).takeUnretainedValue() as String
        return idA.count < idB.count
    }
    print("Found \(sorted.count) registered NiapInput source(s):")
    for src in sorted {
        let id = Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(src, kTISPropertyInputSourceID)).takeUnretainedValue() as String
        let name = Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(src, kTISPropertyLocalizedName)).takeUnretainedValue() as String
        let enableStatus = TISEnableInputSource(src)
        print("  - id=\(id), name=\(name), TISEnableInputSource=\(enableStatus)")
    }
    // Spin RunLoop briefly so HIToolbox flushes AppleEnabledInputSources cleanly
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
}
SWIFT

echo "✅ Installed NiapInput to $DEST_APP"
