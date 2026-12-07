#!/bin/bash
# Pin every third-party GitHub Action in the workflows to a full commit SHA.
#
#   scripts/pin-actions.sh            rewrite .github/workflows/*.yml in place
#   scripts/pin-actions.sh --check    change nothing, exit 1 if any action is unpinned
#   scripts/pin-actions.sh FILE...    operate on the given files only
#
# `uses: owner/repo[/path]@v4` becomes `uses: owner/repo[/path]@<sha> # v4.3.1`: the
# comment is the exact vX.Y.Z release on that commit when one exists, else the original ref.
# The SHA is the PEELED commit of the tag (the ^{} line of git ls-remote, so
# annotated tags resolve to the commit, not the tag object). Only git reads of
# github.com are needed; no API token.
#
# Refuses to touch any file if a tag does not exist. Skipped on purpose: local
# actions (./...), docker:// references, refs that are already a 40-hex SHA, and
# fuzz.yml (owned by the fuzzing track; pass it explicitly to include it).
# To bump a pin: change the trailing comment's tag by hand to the new tag, put
# the tag back in place of the SHA (`@v5`), and re-run; or let Dependabot do it.
set -euo pipefail
cd "$(dirname "$0")/.."

check=0
if [ "${1:-}" = "--check" ]; then
    check=1
    shift
fi
if [ "$#" -gt 0 ]; then
    files=("$@")
else
    files=()
    for f in .github/workflows/*.yml .github/workflows/*.yaml; do
        [ -e "$f" ] || continue
        [ "$(basename "$f")" = fuzz.yml ] && continue
        files+=("$f")
    done
fi

# "uses: owner/repo[/path]@ref" at the start of a step (optionally "- ").
re='^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]+([^[:space:]@]+)@([^[:space:]#]+)'
is_sha() { [[ "$1" =~ ^[0-9a-f]{40}$ ]]; }

declare -A resolved # "owner/repo@ref" -> sha
missing=0
unpinned=0

resolve() { # owner/repo ref -> prints sha, or returns 1
    local repo="$1" ref="$2" out sha exact
    out=$(git ls-remote "https://github.com/$repo" "refs/tags/$ref" "refs/tags/$ref^{}") || {
        echo "error: git ls-remote failed for $repo" >&2
        return 2
    }
    sha=$(awk -v r="refs/tags/$ref^{}" '$2 == r {print $1}' <<<"$out")
    [ -n "$sha" ] || sha=$(awk -v r="refs/tags/$ref" '$2 == r {print $1}' <<<"$out")
    [ -n "$sha" ] || return 1
    # Prefer an exact vX.Y.Z tag on the same commit for the trailing comment, so a
    # floating major (v4) is documented as the release it currently points at.
    exact=$(git ls-remote --tags "https://github.com/$repo" |
        awk -v s="$sha" '$1 == s {sub(".*refs/tags/", "", $2); sub(/\^\{\}$/, "", $2); print $2}' |
        grep -E '^v?[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1 || true)
    echo "$sha ${exact:-$ref}"
}

# Pass 1: resolve everything, change nothing.
for f in "${files[@]}"; do
    while IFS= read -r line; do
        [[ "$line" =~ $re ]] || continue
        action="${BASH_REMATCH[2]}"
        ref="${BASH_REMATCH[3]}"
        case "$action" in ./* | docker://*) continue ;; esac
        is_sha "$ref" && continue
        unpinned=$((unpinned + 1))
        [ "$check" -eq 1 ] && {
            echo "unpinned: $f: $action@$ref"
            continue
        }
        repo=$(cut -d/ -f1,2 <<<"$action")
        key="$repo@$ref"
        [ -n "${resolved[$key]:-}" ] && continue
        if sha=$(resolve "$repo" "$ref"); then
            resolved[$key]="$sha"
        else
            echo "error: $repo has no tag '$ref' ($f). Latest tags:" >&2
            git ls-remote --tags --refs "https://github.com/$repo" | sed 's|.*refs/tags/||' | sort -V | tail -5 | sed 's/^/    /' >&2
            missing=$((missing + 1))
        fi
    done <"$f"
done

if [ "$check" -eq 1 ]; then
    [ "$unpinned" -eq 0 ] && echo "all actions pinned" && exit 0
    exit 1
fi
if [ "$missing" -gt 0 ]; then
    echo "refusing to rewrite anything: $missing tag(s) do not exist. Fix the ref in the workflow and re-run." >&2
    exit 1
fi

# Pass 2: rewrite.
for f in "${files[@]}"; do
    tmp=$(mktemp)
    while IFS= read -r line || [ -n "$line" ]; do
        if [[ "$line" =~ $re ]]; then
            action="${BASH_REMATCH[2]}"
            ref="${BASH_REMATCH[3]}"
            repo=$(cut -d/ -f1,2 <<<"$action")
            read -r sha label <<<"${resolved["$repo@$ref"]:-}"
            if [ -n "$sha" ]; then
                # Replace the whole "@ref [# comment]" tail with "@sha # ref".
                prefix="${line%%"$action@$ref"*}"
                line="${prefix}${action}@${sha} # ${label}"
                echo "pinned $f: $action@$ref -> ${sha:0:12}" >&2
            fi
        fi
        printf '%s\n' "$line"
    done <"$f" >"$tmp"
    cat "$tmp" >"$f"
    rm -f "$tmp"
done
echo "done: $unpinned reference(s) pinned"
