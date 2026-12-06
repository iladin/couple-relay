#!/bin/bash
# Container entrypoint: make sure /data/relay.conf is valid, then serve.
#
# Config sources, in order:
#   1. RELAY_NAME_A/RELAY_TOKEN_A/RELAY_NAME_B/RELAY_TOKEN_B env vars: a fresh
#      relay.conf is written on every start (tokens rotate by restarting).
#   2. An existing $DATA_DIR/relay.conf (mounted file or volume content).
# Refuses to start on missing, short (<24), too long (>128), whitespace-containing
# or placeholder tokens, or on bad names.
set -eu

DATA_DIR="${DATA_DIR:-/data}"
CONF="$DATA_DIR/relay.conf"

die() { echo "entrypoint: $*" >&2; exit 64; }

if [ -n "${RELAY_TOKEN_A:-}${RELAY_TOKEN_B:-}${RELAY_NAME_A:-}${RELAY_NAME_B:-}" ]; then
  : "${RELAY_NAME_A:?RELAY_NAME_A is required}" "${RELAY_TOKEN_A:?RELAY_TOKEN_A is required}"
  : "${RELAY_NAME_B:?RELAY_NAME_B is required}" "${RELAY_TOKEN_B:?RELAY_TOKEN_B is required}"
  case "$RELAY_NAME_A$RELAY_TOKEN_A$RELAY_NAME_B$RELAY_TOKEN_B" in
    *[[:space:]]*) die "names and tokens must not contain whitespace" ;;
  esac
  umask 077
  printf '%s %s\n%s %s\n' "$RELAY_NAME_A" "$RELAY_TOKEN_A" "$RELAY_NAME_B" "$RELAY_TOKEN_B" \
    > "$CONF.tmp" || die "cannot write $CONF.tmp (is $DATA_DIR writable?)"
  mv "$CONF.tmp" "$CONF"
fi

[ -r "$CONF" ] || die "no $CONF: set RELAY_NAME_A/RELAY_TOKEN_A/RELAY_NAME_B/RELAY_TOKEN_B or mount a relay.conf"

lines=0
while read -r name token extra; do
  [ -n "$name" ] || continue
  case "$name" in \#*) continue ;; esac
  lines=$((lines + 1))
  [ -z "${extra:-}" ] || die "relay.conf line $lines has extra fields"
  case "$name" in
    *[!a-z]*) die "name '$name' must be lowercase letters only" ;;
  esac
  [ "${#name}" -le 16 ] || die "name '$name' is longer than 16 chars"
  case "$token" in
    *REPLACE_ME*|*openssl_rand*) die "token for '$name' is still the placeholder" ;;
  esac
  [ "${#token}" -ge 24 ] || die "token for '$name' is shorter than 24 chars (use: openssl rand -hex 24)"
  [ "${#token}" -le 128 ] || die "token for '$name' is longer than 128 chars"
done < "$CONF"
[ "$lines" -eq 2 ] || die "relay.conf must have exactly two entries, found $lines"

exec "$(dirname "$0")/serve.sh"
