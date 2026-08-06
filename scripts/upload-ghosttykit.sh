#!/usr/bin/env bash
# Publishes the locally built GhosttyKit as the prebuilt the release
# workflow consumes.
#
# CI cannot build ghostty (zig fails to link on the hosted runner image),
# so a prerelease tagged "ghosttykit-<key>" is how a dev machine hands one
# over. The key comes from scripts/ghosttykit-key.sh — the same value CI
# asks for and the same value stamped inside the framework — so the name,
# the contents, and the tree that wants it cannot disagree.
#
# Run `make ghostty` first. On a machine where gh is authenticated against
# a different account, prefix with `env -u GITHUB_TOKEN`.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

FRAMEWORK="Frameworks/GhosttyKit.xcframework"
MARKER="$FRAMEWORK/.ghosttykit-key"
KEY="$(./scripts/ghosttykit-key.sh)"

if [ ! -d "$FRAMEWORK" ]; then
  echo "error: $FRAMEWORK not found — run 'make ghostty' first." >&2
  exit 1
fi

if [ ! -f "$MARKER" ]; then
  echo "error: $MARKER missing — rebuild with 'make ghostty' so the" >&2
  echo "       framework records what it was built from." >&2
  exit 1
fi

GOT="$(cat "$MARKER")"
if [ "$GOT" != "$KEY" ]; then
  echo "error: refusing to upload a framework that does not match the tree." >&2
  echo "       built from: $GOT" >&2
  echo "       tree wants: $KEY" >&2
  echo "       run 'make ghostty' to rebuild." >&2
  exit 1
fi

TARBALL="ghosttykit-$KEY.tar.gz"
trap 'rm -f "$ROOT/$TARBALL"' EXIT

echo "packaging $TARBALL ..."
# Paths are relative to the repo root because CI untars in place.
tar -czf "$TARBALL" "$FRAMEWORK" vendor/ghostty/zig-out/share
echo "packaged $(du -h "$TARBALL" | cut -f1)"

gh release create "ghosttykit-$KEY" "$TARBALL" \
  --title "GhosttyKit prebuilt ($KEY)" \
  --prerelease \
  --notes "Prebuilt GhosttyKit.xcframework for CI.

ghostty commit: $(git -C vendor/ghostty rev-parse HEAD)
patches:
$(for p in patches/*.patch; do [ -e "$p" ] && echo "  - $(basename "$p")"; done)

Built by scripts/build-ghosttykit.sh with patches/ applied.
Consumed by .github/workflows/release.yml, which verifies the key
stamped inside the framework before using it."

echo "published ghosttykit-$KEY"
