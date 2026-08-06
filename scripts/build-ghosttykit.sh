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

# QuikTerm carries local changes to the pinned submodule in patches/.
# Applying them here is what makes them survive `git submodule update`,
# which would otherwise discard the working tree and silently rebuild
# stock ghostty. Applying twice is a no-op: a patch that reverse-applies
# cleanly is already in the tree.
for patch in "$ROOT"/patches/*.patch; do
  [ -e "$patch" ] || continue
  name="$(basename "$patch")"
  if git apply --check --reverse "$patch" 2>/dev/null; then
    echo "patch already applied: $name"
  elif git apply "$patch"; then
    echo "patch applied: $name"
  else
    echo "error: failed to apply $name to vendor/ghostty" >&2
    echo "       (submodule may have moved off its pinned commit)" >&2
    exit 1
  fi
done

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

# SwiftPM's classic (native) build system rejects xcframework static
# libraries not named lib*.a ("unexpected binary name … should be
# prefixed with lib") and then links without them. The pinned ghostty
# commit emits the macOS slice as ghostty-internal.a — rename it and
# patch the manifest so both SwiftPM build systems accept it.
PLIST="$ROOT/Frameworks/GhosttyKit.xcframework/Info.plist"
find "$ROOT/Frameworks/GhosttyKit.xcframework" -name '*.a' ! -name 'lib*' | while read -r lib; do
  base="$(basename "$lib")"
  mv "$lib" "$(dirname "$lib")/lib$base"
  sed -i '' "s|<string>$base</string>|<string>lib$base</string>|g" "$PLIST"
  echo "normalized: $base -> lib$base"
done

# A partially-failed zig build can emit an xcframework whose library is
# missing the libghostty exports — which then fails much later at app
# link time with pages of missing symbols. Fail here, clearly, instead.
LIB="$(find "$ROOT/Frameworks/GhosttyKit.xcframework" -path '*macos*' -name '*.a' | head -1)"
# grep must consume all of nm's output: with -q it exits on the first
# match, nm dies with SIGPIPE, and pipefail turns the *success* into a
# failed pipeline.
if [ -z "$LIB" ] || ! nm -gU "$LIB" 2>/dev/null | grep "_ghostty_app_new" >/dev/null; then
  echo "error: GhosttyKit macOS library is missing libghostty symbols" >&2
  echo "       (zig build failed earlier than the tolerated libghostty-vt step)" >&2
  exit 1
fi
# Stamp the framework with the ghostty commit + patch set it was built
# from. A prebuilt is then checkable against the tree consuming it rather
# than trusted by filename alone — the failure that shipped v1.2.0 with
# stock ghostty was an artifact whose name no longer described it.
KEY="$("$ROOT/scripts/ghosttykit-key.sh")"
echo "$KEY" > "$ROOT/Frameworks/GhosttyKit.xcframework/.ghosttykit-key"

echo "OK: Frameworks/GhosttyKit.xcframework ($LIB exports libghostty)"
echo "    key: $KEY"
