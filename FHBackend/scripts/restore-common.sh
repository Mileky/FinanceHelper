#!/bin/sh
set -eu
umask 077
export LC_ALL=C TZ=UTC APP_ENV=demo
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
tmp=$(cd "$tmp" && pwd -P)
cid=

fail() { printf '%s\n' "$1" >&2; exit 1; }

discard_database() {
    if [ -n "$cid" ]; then
        docker rm -fv "$cid" >/dev/null
        cid=
    fi
}

cleanup() {
    if [ -n "$cid" ]; then
        docker rm -fv "$cid" >/dev/null || printf 'Check temporary container %s\n' "$cid" >&2
    fi
    rm -rf -- "$tmp"
}

trap cleanup EXIT
trap 'exit 1' INT TERM HUP

build_tools() {
    cd "$root"
    go build -o "$tmp/" ./cmd/admin ./cmd/migrate
    for migration in db/migrations/*.sql; do
        latest=${migration##*/}
    done
    version=$(echo "${latest%%_*}" | sed 's/^0*//')
    cd "$tmp"
}

start_database() {
    [ -z "$cid" ] || fail 'A drill container is already running'
    if [ -n "${DOCKER_HOST:-}" ] && [ -z "${DOCKER_CONTEXT:-}" ]; then
        endpoint=$DOCKER_HOST
    else
        endpoint=$(docker context inspect --format '{{.Endpoints.docker.Host}}')
    fi
    case "$endpoint" in
        unix://*|npipe://*|tcp://127.0.0.1:*) ;;
        *) fail 'Restore requires a local Docker context' ;;
    esac
    password=$(openssl rand -hex 24)
    cid=$(POSTGRES_PASSWORD="$password" docker run -d --init -e POSTGRES_PASSWORD -e POSTGRES_USER=finance \
        -e POSTGRES_DB=finance_restore_test -e PGDATABASE=finance_restore_test -e PGUSER=finance \
        -p 127.0.0.1::5432 postgres:17.9-bookworm)
    port=$(docker port "$cid" 5432/tcp)
    case "$port" in 127.0.0.1:*) ;; *) fail 'Expected a loopback port' ;; esac
    unset DATABASE_URL
    attempts=0
    until docker exec "$cid" pg_isready -qh 127.0.0.1; do
        attempts=$((attempts+1))
        [ "$attempts" -le 60 ] || fail 'PostgreSQL startup timeout'
        sleep 1
    done
}

prepare_roles() {
    PG_MIGRATOR_PASSWORD=$(openssl rand -hex 32)
    PG_API_PASSWORD=$(openssl rand -hex 32)
    PG_WORKER_PASSWORD=$(openssl rand -hex 32)
    PG_SCHEDULER_PASSWORD=$(openssl rand -hex 32)
    PG_OUTBOX_PASSWORD=$(openssl rand -hex 32)
    PG_BACKUP_PASSWORD=$(openssl rand -hex 32)
    docker exec "$cid" mkdir -p /tmp/finance/scripts /tmp/finance/db
    docker cp "$root/scripts/db-roles.sh" "$cid:/tmp/finance/scripts/"
    docker cp "$root/db/roles" "$cid:/tmp/finance/db/"
    (
        export PG_MIGRATOR_PASSWORD PG_API_PASSWORD PG_WORKER_PASSWORD
        export PG_SCHEDULER_PASSWORD PG_OUTBOX_PASSWORD PG_BACKUP_PASSWORD
        docker exec -e PG_MIGRATOR_PASSWORD -e PG_API_PASSWORD -e PG_WORKER_PASSWORD \
            -e PG_SCHEDULER_PASSWORD -e PG_OUTBOX_PASSWORD -e PG_BACKUP_PASSWORD \
            "$cid" sh /tmp/finance/scripts/db-roles.sh prepare
    )
    migrator_url="postgres://finance_migrator:$PG_MIGRATOR_PASSWORD@$port/finance_restore_test?sslmode=disable"
    api_url="postgres://finance_api:$PG_API_PASSWORD@$port/finance_restore_test?sslmode=disable"
    worker_url="postgres://finance_worker:$PG_WORKER_PASSWORD@$port/finance_restore_test?sslmode=disable"
}

grant_roles() {
    docker exec "$cid" sh /tmp/finance/scripts/db-roles.sh grant
}

backup_exec() {
    PGPASSWORD="$PG_BACKUP_PASSWORD" docker exec -i -e PGUSER=finance_backup -e PGHOST=127.0.0.1 \
        -e PGPASSWORD "$cid" "$@"
}

verify_archive() (
    cd "$tmp/archive"
    if command -v sha256sum >/dev/null; then
        sha256sum database.dump manifest
    else
        shasum -a 256 database.dump manifest
    fi > "$tmp/checksums"
    cmp -s database.dump.sha256 "$tmp/checksums" || fail 'Backup checksum mismatch'
    grep -qx "schema_version=$version" manifest || fail 'Use the application revision that created this schema'
    sed '1d' manifest > "$tmp/expected"
)

compare_inventory() {
    backup_exec sh -s -- inventory < "$root/scripts/backup.sh" > "$tmp/actual"
    cmp -s "$tmp/expected" "$tmp/actual" || fail 'Restored inventory differs from the backup manifest'
}

restore_database() {
    verify_archive
    start_database
    docker exec -i "$cid" pg_restore -w --no-owner --no-acl -1 \
        --section=pre-data --section=data -d finance_restore_test < archive/database.dump
    docker exec -i "$cid" psql -X -w -q -1 -v ON_ERROR_STOP=1 -f - <<'SQL'
UPDATE ledger_transactions SET posting_xid = '0'::xid8;
UPDATE budget_versions SET creator_xid = '0'::xid8;
UPDATE debts SET change_xid = '0'::xid8;
SQL
    docker exec -i "$cid" pg_restore -w --no-owner --no-acl -1 \
        --section=post-data -d finance_restore_test < archive/database.dump
    prepare_roles
    grant_roles
    compare_inventory
    DATABASE_URL="$migrator_url" ./migrate version
    DATABASE_URL="$api_url" ./admin reconcile-ledger
    DATABASE_URL="$worker_url" ./admin reconcile-analytics --repair
    DATABASE_URL="$worker_url" ./admin reconcile-analytics
    compare_inventory
}
