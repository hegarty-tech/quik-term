#!/usr/bin/env bash
# Prints the identity of a GhosttyKit build: the pinned ghostty commit
# plus a digest of the patches/ applied on top of it.
#
# Everything that names a GhosttyKit artifact — the CI cache key, the
# prebuilt release tag, the marker written into the framework — derives
# from this one value, so those names cannot drift apart.
#
# Keying on the submodule SHA alone is what shipped v1.2.0 with stock
# ghostty: patches/ gained the cmd-click patch, the submodule SHA did not
# move, and CI happily reused a prebuilt that predated the patch. A
# prebuilt is only interchangeable with a source build if the patches
# match too, so the patches are part of the identity.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

SHA="$(git -C "$ROOT/vendor/ghostty" rev-parse HEAD)"

# Bash sorts the glob, so the digest is stable across machines. Content
# is what matters, not filenames — a renamed patch is the same build.
patches=("$ROOT"/patches/*.patch)
if [ -e "${patches[0]}" ]; then
  digest="$(cat "${patches[@]}" | shasum -a 256 | cut -c1-12)"
else
  digest="none"
fi

echo "$SHA-$digest"
