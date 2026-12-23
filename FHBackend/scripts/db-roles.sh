#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
export PGCONNECT_TIMEOUT=10
case "${PGDATABASE:-}" in
    finance_dev|finance_restore_test|finance_disposable_test) ;;
    *) echo 'Expected a dedicated Finance Helper database' >&2; exit 1 ;;
esac
run_sql() {
    psql -X -w -q -1 -v ON_ERROR_STOP=1 -f "db/roles/$1.sql"
}
case "${1:-}" in
    prepare)
        set -- "${PG_MIGRATOR_PASSWORD:?}" "${PG_API_PASSWORD:?}" "${PG_WORKER_PASSWORD:?}" \
               "${PG_SCHEDULER_PASSWORD:?}" "${PG_OUTBOX_PASSWORD:?}" "${PG_BACKUP_PASSWORD:?}"
        seen=,
        for secret do
            case "$secret" in *[!0-9a-f]*) echo 'Expected random hex passwords' >&2; exit 1 ;; esac
            case "$seen" in *,"$secret",*) echo 'Duplicate database passwords' >&2; exit 1 ;; esac
            [ "${#secret}" -ge 48 ] && [ "${#secret}" -le 64 ] && [ "$secret" != "${PGPASSWORD:-}" ] ||
                { echo 'Expected independent database passwords (48 to 64 hex digits)' >&2; exit 1; }
            seen="$seen$secret,"
        done
        [ ! -t 0 ] || { echo 'Run the bootstrap job without a TTY (-T)' >&2; exit 1; }
        for secret do printf '%s\n%s\n' "$secret" "$secret"; done | run_sql prepare
        ;;
    grant) run_sql grants ;;
    *) echo 'usage: db-roles.sh prepare|grant' >&2; exit 1 ;;
esac
