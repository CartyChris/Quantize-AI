#!/bin/sh
# Rewrites MANIFEST.sha256: the SHA-256 of every file git tracks, except the manifest itself. Run it after the last edit of a commit.
set -eu
cd "$(dirname "$0")/.."
sum() { if command -v shasum >/dev/null; then shasum -a 256 "$@"; else sha256sum "$@"; fi; }
git ls-files | grep -v '^MANIFEST.sha256$' | sed 's#^#./#' | LC_ALL=C sort | while IFS= read -r f; do sum "$f"; done > MANIFEST.sha256
wc -l < MANIFEST.sha256
