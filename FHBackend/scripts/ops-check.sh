#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
fail() { echo "$1" >&2; exit 1; }
for script in scripts/*.sh; do sh -n "$script"; done
grep -qx 'POSTGRES_PASSWORD=__DEV_PASSWORD__' .env.example || fail "Unsafe PostgreSQL example"
grep -qx 'RABBITMQ_PASSWORD=__BROKER_PASSWORD__' .env.example || fail "Unsafe broker example"
grep -qx 'ASYNC_REPLAY_ENABLED=false' .env.example || fail "Replay enabled by default"
for role in MIGRATOR API WORKER SCHEDULER OUTBOX BACKUP; do
    grep -qx "PG_${role}_PASSWORD=__${role}_PASSWORD__" .env.example || fail "Missing role password placeholder"
done
if grep -Eq '^DATABASE_URL=' .env.example || grep -q 'postgres://finance:' compose.yaml; then
    fail "Shared database URL is forbidden in local deployment templates"
fi
set -- deploy compose.yaml Dockerfile
if [ -d .github/workflows ]; then
    set -- "$@" .github/workflows
fi
if grep -rEql -- '-----BEGIN ([A-Z0-9 ]+ )?PRIVATE KEY-----|://[^/: ]+:[a-zA-Z0-9_-]{16,}@|:latest([[:space:]]|$)' \
    "$@"; then
    fail "Unexpected key material, credentials or mutable latest tag in deployment files"
fi
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if git ls-files | grep -Ev '(^|/)\.env\.example$' | grep -Eq '(^|/)\.env($|\.)|\.(key|pem|dump)(\.sha256)?$'; then
        fail "Local configuration, keys or archives in version control"
    fi
    if git grep -qIE -e '^-----BEGIN ([A-Z0-9 ]+ )?PRIVATE KEY-----' -- .; then
        fail "Private key header in version control"
    fi
    if [ -n "${MIGRATION_BASE:-}" ]; then
        git rev-parse --verify "$MIGRATION_BASE^{commit}" >/dev/null
        git diff --no-renames --exit-code --quiet --diff-filter=MDT "$MIGRATION_BASE" HEAD -- db/migrations ||
            fail "Applied migrations must be immutable. Add a new migration and document rollback."
    fi
fi
echo "Deployment preflight OK"
