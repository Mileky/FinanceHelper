#!/bin/sh
set -eu
umask 077
target=${1:-.env}
fail() { echo "$1" >&2; exit 1; }
[ ! -L "$target" ] || fail "Refusing to replace a symlink"
tmp=$(mktemp "$target.XXXXXXXX")
trap 'rm -f -- "$tmp"' EXIT
trap 'exit 1' INT TERM HUP

if [ -e "$target" ]; then
    [ -f "$target" ] || fail "Expected a regular configuration file"
    awk '
        /^[[:space:]]*(export[[:space:]]+)?(DATABASE_URL|POSTGRES_PASSWORD|PG_(MIGRATOR|API|WORKER|SCHEDULER|OUTBOX|BACKUP)_PASSWORD)[[:space:]]*=/ {
            key = substr($0,1,index($0,"=")-1)
            if (key ~ /[[:space:]]/ || seen[key]++) exit 1
        }
        /^POSTGRES_PASSWORD=/ { password = substr($0,19) }
        /^DATABASE_URL=/ { url = $0; next }
        { print }
        END {
            if (!password || password == "__DEV_PASSWORD__") exit 1
            if (url && url != "DATABASE_URL=postgres://finance:" password "@127.0.0.1:55482/finance_dev?sslmode=disable&pool_max_conns=10") exit 1
        }
    ' "$target" > "$tmp" || fail "Custom local configuration. Review the database role settings before upgrading."
else
    pg=$(openssl rand -hex 32)
    mq=$(openssl rand -hex 32)
    export pg mq
    awk '{
        sub(/__DEV_PASSWORD__/, ENVIRON["pg"])
        sub(/__BROKER_PASSWORD__/, ENVIRON["mq"])
        if ($0 !~ /^PG_[A-Z]+_PASSWORD=/) print
    }' .env.example > "$tmp"
    unset pg mq
fi
for role in MIGRATOR API WORKER SCHEDULER OUTBOX BACKUP; do
    key="PG_${role}_PASSWORD"
    if ! grep -q "^$key=" "$tmp"; then
        secret=$(openssl rand -hex 32)
        printf '%s=%s\n' "$key" "$secret" >> "$tmp"
    fi
    grep -Eq "^$key=[0-9a-f]{48,64}$" "$tmp" || fail "Expected a random hex password for $key"
done
if [ -f "$target" ] && cmp -s "$tmp" "$target"; then
    exit 0
fi
mv "$tmp" "$target"
