#!/usr/bin/env bash
# Prepare the Traceway overlay (deploy/compose.traceway.yaml):
#   - deploy/traceway/bootstrap.yaml: organization, one owner and a "couple-relay"
#     project with a token you never have to copy from a dashboard
#   - TRACEWAY_TOKEN and TRACEWAY_JWT_SECRET appended to deploy/.env
#
#   scripts/setup-traceway.sh --email you@example.com [--name "Your Name"] [--force]
#
# The owner password is read from TRACEWAY_PASSWORD or prompted for. It is stored as
# a bcrypt hash when htpasswd, mkpasswd or python3-bcrypt is available, otherwise as
# plain text in the (mode 600, gitignored) bootstrap file, with a warning.
# Traceway applies the file only on its first start, while its database is empty.
set -euo pipefail
cd "$(dirname "$0")/.."

EMAIL="" NAME="" FORCE=0
while [ $# -gt 0 ]; do
    case "$1" in
    --email)
        EMAIL="${2:?}"
        shift 2
        ;;
    --name)
        NAME="${2:?}"
        shift 2
        ;;
    --force)
        FORCE=1
        shift
        ;;
    -h | --help)
        sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
    *)
        echo "unknown option: $1" >&2
        exit 64
        ;;
    esac
done
[[ "$EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[a-zA-Z]{2,}$ ]] || {
    echo "--email name@domain.tld is required (it is your Traceway sign-in; it need not receive mail)" >&2
    exit 64
}
[ -n "$NAME" ] || NAME="${EMAIL%%@*}"
case "$NAME" in *[\'\"\\]*)
    echo "--name must not contain quotes or backslashes" >&2
    exit 64
    ;;
esac

BOOT=deploy/traceway/bootstrap.yaml
ENVF=deploy/.env
if [ -e "$BOOT" ] && [ "$FORCE" != 1 ]; then
    echo "$BOOT exists; refusing to overwrite (use --force; Traceway ignores it once its database exists)." >&2
    exit 73
fi
if [ -e "$ENVF" ] && grep -q '^TRACEWAY_TOKEN=' "$ENVF" && [ "$FORCE" != 1 ]; then
    echo "$ENVF already has TRACEWAY_TOKEN; use --force to replace it." >&2
    exit 73
fi
command -v openssl >/dev/null || {
    echo "openssl is required" >&2
    exit 69
}

PASS="${TRACEWAY_PASSWORD:-}"
if [ -z "$PASS" ]; then
    read -r -s -p "Traceway owner password (8-72 chars): " PASS
    echo
fi
[ "${#PASS}" -ge 8 ] && [ "${#PASS}" -le 72 ] || {
    echo "password must be 8 to 72 characters" >&2
    exit 64
}

HASH=""
if command -v htpasswd >/dev/null; then
    HASH=$(htpasswd -nbBC 12 x "$PASS" | cut -d: -f2-)
elif command -v mkpasswd >/dev/null; then
    HASH=$(printf '%s\n' "$PASS" | mkpasswd -m bcrypt -R 12 -s)
elif python3 -c 'import bcrypt' 2>/dev/null; then
    HASH=$(P="$PASS" python3 -c 'import bcrypt,os;print(bcrypt.hashpw(os.environ["P"].encode(),bcrypt.gensalt(12)).decode())')
fi

TOKEN="couple-relay-$(openssl rand -hex 16)"
SECRET=$(openssl rand -hex 32)

umask 077
mkdir -p deploy/traceway
{
    echo "organization:"
    echo "  name: couple-relay"
    echo "users:"
    echo "  - email: '$EMAIL'"
    echo "    name: '$NAME'"
    echo "    role: owner"
    if [ -n "$HASH" ]; then
        echo "    passwordHash: '$HASH'"
    else
        # YAML single-quoted scalar: double any single quote.
        echo "    password: '${PASS//\'/\'\'}'"
    fi
    echo "projects:"
    echo "  - name: couple-relay"
    echo "    framework: opentelemetry"
    echo "    token: $TOKEN"
} >"$BOOT"
chmod 600 "$BOOT"
[ -n "$HASH" ] || echo "warning: no bcrypt tool found (htpasswd, mkpasswd, python3-bcrypt); $BOOT holds the password in plain text" >&2

touch "$ENVF"
chmod 600 "$ENVF"
tmp=$(mktemp)
grep -v '^TRACEWAY_TOKEN=\|^TRACEWAY_JWT_SECRET=' "$ENVF" >"$tmp" || true
{
    cat "$tmp"
    echo "TRACEWAY_TOKEN=$TOKEN"
    echo "TRACEWAY_JWT_SECRET=$SECRET"
} >"$ENVF"
rm -f "$tmp"

echo "wrote $BOOT and TRACEWAY_* in $ENVF (both gitignored, mode 600)"
echo "start: docker compose -f deploy/compose.yaml -f deploy/compose.traceway.yaml up -d"
echo "then sign in at http://127.0.0.1:\${TRACEWAY_PORT:-8080} as $EMAIL"
