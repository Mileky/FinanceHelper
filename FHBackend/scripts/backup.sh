#!/bin/sh
set -eu
umask 077
export LC_ALL=C TZ=UTC PGCONNECT_TIMEOUT=10
daily=${BACKUP_DAILY:-7}
weekly=${BACKUP_WEEKLY:-4}

fail() { printf '%s\n' "$1" >&2; exit 1; }

inventory() {
    psql -X -w -qAt -v ON_ERROR_STOP=1 -v capture="$1" <<'SQL'
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
\if :capture
SELECT pg_export_snapshot() AS snapshot \gset
SELECT 'snapshot_utc=' || to_char(transaction_timestamp() AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"');
\setenv BACKUP_SNAPSHOT :snapshot
\! pg_dump -w --format=custom --no-owner --no-acl --snapshot="$BACKUP_SNAPSHOT" --file=database.dump && touch exported
\endif
SELECT 'pg_major=' || (current_setting('server_version_num')::integer / 10000);
SELECT 'timezone=' || current_setting('TimeZone');
SELECT 'schema_version=' || max(version_id) FROM goose_db_version WHERE is_applied;
SELECT 'accounts=' || count(*) FROM financial_accounts;
SELECT 'operations=' || count(*) FROM financial_operations;
SELECT 'revisions=' || count(*) FROM operation_revisions;
SELECT 'history_digest=' || encode(sha256(coalesce(string_agg(
    sha256(convert_to(to_jsonb(r)::text,'UTF8')), ''::bytea ORDER BY owner_id,operation_id,revision),
    ''::bytea)),'hex') FROM operation_revisions r;
SELECT 'transactions=' || count(*) FROM ledger_transactions;
SELECT 'entries=' || count(*) FROM ledger_entries;
SELECT 'balances=' || count(*) FROM ledger_balances;
SELECT 'balance_digest=' || encode(sha256(convert_to(coalesce(string_agg(
    owner_id::text || '/' || ledger_account_id::text || '/' || normal_balance::text,
    ',' ORDER BY owner_id,ledger_account_id),''),'UTF8')),'hex') FROM ledger_balances;
SELECT 'outbox=' || count(*) FROM outbox_events;
SELECT 'inbox=' || count(*) FROM processed_inbox_events;
SELECT 'imports=' || count(*) FROM import_batches;
COMMIT;
SQL
}

archives() {
    find . -mindepth 2 -maxdepth 2 -type f -name database.dump.sha256 -printf '%h\n' |
        sed 's,^\./,,' |
        grep -E '^fhb-[0-9]{8}T[0-9]{15}Z-[0-9]{4}W[0-9]{2}$' |
        sort -r
}

rotate() {
    archives | awk -v days="$daily" -v weeks="$weekly" '{
            d=substr($0,5,8); w=substr($0,31)
            keep=0
            if (!day[d]++ && ++nd<=days) keep=1
            if (!week[w]++ && ++nw<=weeks) keep=1
            if (!keep) print
        }' | while IFS= read -r name; do
            if [ -f "$name/database.dump.sha256" ] && [ ! -L "$name" ]; then
                rm -f -- "$name/database.dump" "$name/manifest" "$name/database.dump.sha256"
                rmdir -- "$name"
            fi
        done
}

status() {
    cd /backups
    latest=$(archives | head -1)
    test -n "$latest" || fail 'No completed backup'
    cd "$latest"
    for file in database.dump manifest database.dump.sha256; do
        [ -f "$file" ] && [ ! -L "$file" ] || fail 'Missing backup file'
    done
    sha256sum database.dump manifest | cmp -s - database.dump.sha256 || fail 'Backup checksum mismatch'
    timestamp=$(sed -n 's/^snapshot_utc=//p' manifest)
    test -n "$timestamp" || fail 'Missing snapshot timestamp'
    epoch=$(date -d "$timestamp" +%s)
    age=$(($(date +%s)-epoch))
    [ "$age" -ge 0 ] && [ "$age" -le 86400 ] || fail 'Backup age outside 0..86400 seconds'
    printf 'backup_healthy %s age_seconds=%s\n' "$latest" "$age"
}

snapshot() {
    cd /backups
    pending=$(mktemp -d .pending.XXXXXXXX)
    trap 'rm -f -- "$pending/database.dump" "$pending/manifest" "$pending/exported" "$pending/database.dump.sha256"; rmdir -- "$pending" 2>/dev/null || :' EXIT
    name=$(date -u +fhb-%Y%m%dT%H%M%S%NZ-%GW%V)
    (
        cd "$pending"
        inventory on > manifest
        test -f exported && test -s database.dump || fail "pg_dump did not complete"
        rm exported
        pg_restore --list database.dump >/dev/null
        sha256sum database.dump manifest >database.dump.sha256
    )
    mv -T -- "$pending" "$name"
    trap - EXIT
    rotate
    printf 'backup_ok %s/database.dump\n' "$name"
}

stop_loop() {
    if [ -n "$sleeper" ]; then
        kill "$sleeper" 2>/dev/null || :
        wait "$sleeper" 2>/dev/null || :
    fi
    exit 0
}

for count in "$daily" "$weekly"; do
    case "$count" in *[!0-9]*|'') fail 'Retention must be an integer in 1..365' ;; esac
    [ "$count" -ge 1 ] && [ "$count" -le 365 ] || fail 'Retention must be an integer in 1..365'
done
case "${1:-once}" in
    once) snapshot ;;
    status) status ;;
    inventory) inventory off ;;
    loop)
        sleeper=
        trap stop_loop TERM INT
        while :; do
            if sh "$0" once; then
                pause=82800
            else
                echo "backup_failed retry_seconds=300" >&2
                pause=300
            fi
            sleep "$pause" &
            sleeper=$!
            wait "$sleeper"
            sleeper=
        done ;;
    *) fail 'usage: backup.sh once|loop|status|inventory' ;;
esac
