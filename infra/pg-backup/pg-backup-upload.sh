#!/bin/sh
set -eu

backups=${PG_BACKUP_DIR:-/backups}
remote=${PG_BACKUP_RCLONE_REMOTE:-}
marker=$backups/.ultimo-upload

if [ "${1:-}" = --check ]; then
    [ -n "$remote" ] || exit 0
    modified=$(stat -c %Y "$marker" 2>/dev/null) || exit 1
    [ "$(( $(date +%s) - modified ))" -lt 93600 ]
    exit
fi

while :; do
    status=0
    if [ -z "$remote" ]; then
        echo 'AVISO: sem cópia fora da VPS'
    elif rclone copy "$backups" "$remote" --include 'agenteos-*.dump' --config /dev/null >/dev/null; then
        touch "$marker"
    else
        echo 'ERRO: falha no rclone copy' >&2
        status=1
    fi
    [ "${PG_BACKUP_ONCE:-0}" != 1 ] || exit "$status"
    sleep 3600
done
