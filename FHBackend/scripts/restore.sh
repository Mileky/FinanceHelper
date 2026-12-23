#!/bin/sh
. "$(dirname "$0")/restore-common.sh"
case "${BACKUP_FILE:-}" in
    /*/database.dump) ;;
    *) fail 'Set BACKUP_FILE to an absolute path ending in /database.dump' ;;
esac
mkdir "$tmp/archive"
for file in database.dump manifest database.dump.sha256; do
    src="${BACKUP_FILE%/*}/$file"
    [ -f "$src" ] && [ ! -L "$src" ] || fail 'Expected three regular files in the backup directory'
    cp "$src" "$tmp/archive/$file"
done
build_tools
restore_database
printf 'restore_ok container=%s loopback=%s\ndocker exec -it %s psql\ndocker rm -fv %s\n' "$cid" "$port" "$cid" "$cid"
cid=
