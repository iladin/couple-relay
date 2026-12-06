#!/bin/sh
# Print the version string stamped into the relay binary.
#   $VERSION (env or make VERSION=...) wins outright; otherwise
#   <VERSION file | .release-please-manifest.json "." key | 0.1.0>[+<git short sha>]
# Only [A-Za-z0-9._+-] survive, so the value is safe inside JSON and COBOL literals.
cd "$(dirname "$0")/.." || exit 1
if [ -n "${VERSION:-}" ]; then
    v=$VERSION
else
    v=
    [ -r VERSION ] && v=$(head -n1 VERSION)
    [ -z "$v" ] && [ -r .release-please-manifest.json ] &&
        v=$(sed -n 's/.*"\.": *"\([^"]*\)".*/\1/p' .release-please-manifest.json | head -n1)
    [ -z "$v" ] && v=0.1.0
    sha=$(git rev-parse --short HEAD 2>/dev/null) && [ -n "$sha" ] && v="$v+$sha"
fi
v=$(printf '%s' "$v" | tr -cd 'A-Za-z0-9._+-' | cut -c1-64)
printf '%s\n' "${v:-0.1.0}"
