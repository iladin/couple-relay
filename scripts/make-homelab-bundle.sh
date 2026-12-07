#!/usr/bin/env bash
# Build the offline install bundle for deploy/homelab/install.sh:
#   scripts/make-homelab-bundle.sh <couple-relay-image.tar.gz> <version-file> <out-dir>
# The image comes from the container workflow (manual run: artifact couple-relay-image).
set -euo pipefail
IMG="${1:?image tarball}" VER="${2:?version file}" OUT="${3:?out dir}"
cd "$(dirname "$0")/.."
mkdir -p "$OUT"
if git rev-parse --git-dir >/dev/null 2>&1; then
    git archive --format=tar HEAD | gzip -9 >"$OUT/couple-relay-src.tar.gz"
else # CI checks out a tarball without .git (SHA-256 workaround)
    tar --exclude=./.git --exclude=./deploy/.env --exclude=./deploy/traceway \
        --exclude="./$(basename "$OUT")" --exclude='./couple-relay-image.*' -czf "$OUT/couple-relay-src.tar.gz" .
fi
cp "$IMG" "$OUT/couple-relay-image.tar.gz"
cp "$VER" "$OUT/couple-relay-image.version"
cp deploy/homelab/install.sh "$OUT/install.sh"
(cd "$OUT" && sha256sum couple-relay-* install.sh >SHA256SUMS)
ls -la "$OUT"
