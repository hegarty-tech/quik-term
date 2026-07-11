#!/usr/bin/env bash
# Builds GhosttyKit.xcframework from the pinned vendor/ghostty submodule.
# Requires zig 0.15.x (https://ziglang.org/download/) and Xcode.
#
# The pinned commit also unconditionally builds libghostty-vt.dylib, which
# fails to compile against the macOS 27 SDK (zig 0.15.2 bundled-libcxx
# INFINITY issue). QuikTerm never links libghostty-vt, so the zig exit code
# is tolerated and the artifacts we actually need are verified explicitly.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

ZIG_VERSION="$(zig version 2>/dev/null || true)"
case "$ZIG_VERSION" in
  0.15.*) ;;
  "") echo "error: zig not found. Install zig 0.15.x (e.g. from ziglang.org/download)." >&2; exit 1 ;;
  *) echo "error: zig $ZIG_VERSION found, but ghostty needs 0.15.x." >&2; exit 1 ;;
esac

cd "$ROOT/vendor/ghostty"

# Remove prior outputs so the existence checks below prove THIS run
# produced them — any nonzero exit (not only the known libghostty-vt
# failure) would otherwise pass on stale artifacts.
rm -rf macos/GhosttyKit.xcframework zig-out/share/terminfo zig-out/share/ghostty

zig build -Demit-xcframework -Doptimize=ReleaseFast || \
  echo "warn: zig build exited nonzero (known libghostty-vt failure); verifying needed artifacts" >&2

for path in macos/GhosttyKit.xcframework zig-out/share/terminfo zig-out/share/ghostty; do
  if [ ! -e "$path" ]; then
    echo "error: expected build artifact missing: vendor/ghostty/$path" >&2
    exit 1
  fi
done

rm -rf "$ROOT/Frameworks/GhosttyKit.xcframework"
mkdir -p "$ROOT/Frameworks"
cp -R macos/GhosttyKit.xcframework "$ROOT/Frameworks/"
echo "OK: Frameworks/GhosttyKit.xcframework"
