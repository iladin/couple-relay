#!/bin/bash
# Container entrypoint: make sure /data/relay.conf is valid, then serve.
#
# Config sources, in order:
#   1. RELAY_NAME_A/RELAY_TOKEN_A/RELAY_NAME_B/RELAY_TOKEN_B env vars: a fresh
#      relay.conf is written on every start (tokens rotate by restarting).
#   2. An existing $DATA_DIR/relay.conf (mounted file or volume content).
#      Optional, env mode only: RELAY_ALLOW_HOSTS and RELAY_ALLOW_ORIGINS
#      (comma-separated) become "allow-host" / "allow-origin" lines.
# With any allow-host configured, the Host header of every request must be on
# the list, including the container health check (Host: localhost over
# 127.0.0.1), so this script makes sure "localhost" and "127.0.0.1" are listed.
# The relay accepts at most 4 allow-host and 4 allow-origin lines.
# Refuses to start on missing, short (<24), too long (>128), whitespace-containing
# or placeholder tokens, or on bad names.
set -eu

DATA_DIR="${DATA_DIR:-/data}"
CONF="$DATA_DIR/relay.conf"

die() {
    echo "entrypoint: $*" >&2
    exit 64
}
warn() { echo "entrypoint: warning: $*" >&2; }

# split_list "a, b,c" -> one trimmed, non-empty item per line (lower-cased).
split_list() {
    local item
    local IFS=,
    for item in $1; do
        item="${item#"${item%%[![:space:]]*}"}"
        item="${item%"${item##*[![:space:]]}"}"
        [ -n "$item" ] || continue
        case "$item" in
        *[[:space:]]* | *\#*) die "invalid allow-list entry '$item'" ;;
        esac
        printf '%s\n' "$item" | tr '[:upper:]' '[:lower:]'
    done
}

# add_local_hosts "<host list, newline separated>" -> list plus localhost and 127.0.0.1.
add_local_hosts() {
    local out="$1" h
    for h in localhost 127.0.0.1; do
        printf '%s\n' "$out" | grep -qxF "$h" || out="$out"$'\n'"$h"
    done
    printf '%s\n' "$out" | sed '/^$/d'
}

if [ -n "${RELAY_TOKEN_A:-}${RELAY_TOKEN_B:-}${RELAY_NAME_A:-}${RELAY_NAME_B:-}" ]; then
    : "${RELAY_NAME_A:?RELAY_NAME_A is required}" "${RELAY_TOKEN_A:?RELAY_TOKEN_A is required}"
    : "${RELAY_NAME_B:?RELAY_NAME_B is required}" "${RELAY_TOKEN_B:?RELAY_TOKEN_B is required}"
    case "$RELAY_NAME_A$RELAY_TOKEN_A$RELAY_NAME_B$RELAY_TOKEN_B" in
    *[[:space:]]*) die "names and tokens must not contain whitespace" ;;
    esac
    hosts=$(split_list "${RELAY_ALLOW_HOSTS:-}")
    origins=$(split_list "${RELAY_ALLOW_ORIGINS:-}")
    if [ -n "$hosts" ]; then
        hosts=$(add_local_hosts "$hosts")
    fi
    [ "$(printf '%s' "$hosts" | grep -c .)" -le 4 ] ||
        die "at most 4 allow-host entries (localhost and 127.0.0.1 are added automatically)"
    [ "$(printf '%s' "$origins" | grep -c .)" -le 4 ] || die "at most 4 allow-origin entries"
    umask 077
    {
        printf '%s %s\n%s %s\n' "$RELAY_NAME_A" "$RELAY_TOKEN_A" "$RELAY_NAME_B" "$RELAY_TOKEN_B"
        [ -z "$hosts" ] || printf '%s\n' "$hosts" | sed 's/^/allow-host /'
        [ -z "$origins" ] || printf '%s\n' "$origins" | sed 's/^/allow-origin /'
    } >"$CONF.tmp" || die "cannot write $CONF.tmp (is $DATA_DIR writable?)"
    mv "$CONF.tmp" "$CONF"
fi

[ -r "$CONF" ] || die "no $CONF: set RELAY_NAME_A/RELAY_TOKEN_A/RELAY_NAME_B/RELAY_TOKEN_B or mount a relay.conf"

lines=0
conf_hosts=""
while read -r name token extra; do
    [ -n "$name" ] || continue
    case "$name" in \#*) continue ;; esac
    case "$name" in
    allow-host | allow-origin)
        [ -n "${token:-}" ] && [ -z "${extra:-}" ] || die "'$name' needs exactly one value"
        [ "$name" != allow-host ] || conf_hosts="$conf_hosts"$'\n'"$(printf '%s' "$token" | tr '[:upper:]' '[:lower:]')"
        continue
        ;;
    esac
    lines=$((lines + 1))
    [ -z "${extra:-}" ] || die "relay.conf line $lines has extra fields"
    case "$name" in
    *[!a-z]*) die "name '$name' must be lowercase letters only" ;;
    esac
    [ "${#name}" -le 16 ] || die "name '$name' is longer than 16 chars"
    case "$token" in
    *REPLACE_ME* | *openssl_rand*) die "token for '$name' is still the placeholder" ;;
    esac
    [ "${#token}" -ge 24 ] || die "token for '$name' is shorter than 24 chars (use: openssl rand -hex 24)"
    [ "${#token}" -le 128 ] || die "token for '$name' is longer than 128 chars"
done <"$CONF"
[ "$lines" -eq 2 ] || die "relay.conf must have exactly two entries, found $lines"

# Mounted relay.conf with allow-host lines: the health check sends
# "Host: localhost", so those names must be on the list.
conf_hosts=$(printf '%s\n' "$conf_hosts" | sed '/^$/d')
if [ -n "$conf_hosts" ]; then
    for h in localhost 127.0.0.1; do
        printf '%s\n' "$conf_hosts" | grep -qxF "$h" && continue
        if [ "$(printf '%s\n' "$conf_hosts" | grep -c .)" -lt 4 ] && [ -w "$CONF" ]; then
            printf 'allow-host %s\n' "$h" >>"$CONF"
            conf_hosts="$conf_hosts"$'\n'"$h"
        else
            warn "$CONF has allow-host lines but not '$h' (file read-only or 4 hosts already);" \
                "the container health check will get 403 until you add 'allow-host $h'"
        fi
    done
fi

exec "$(dirname "$0")/serve.sh"
