#!/bin/sh
set -eu

backups=${PG_BACKUP_DIR:-/backups}
export TZ=${TZ:-America/Sao_Paulo}
export LC_ALL=C

prune() {
    set -- "$backups"/agenteos-*.dump
    while [ "$#" -gt 7 ]; do
        rm -- "$1" || return 1
        shift
    done
}

if [ "${1:-}" = --check ]; then
    [ ! -e "$backups/.alerta-attoptions" ] || exit 1
    newest=/tmp/pg-backup-started
    for dump in "$backups"/agenteos-*.dump; do
        [ ! -f "$dump" ] || newest=$dump
    done
    modified=$(stat -c %Y "$newest" 2>/dev/null) || exit 1
    [ "$(( $(date +%s) - modified ))" -lt "$(( ${PG_BACKUP_MAX_AGE_H:-26} * 3600 ))" ]
    exit
fi

touch /tmp/pg-backup-started
rm -f -- "$backups"/.parcial-*

inspect_attoptions() {
    schema=$(pg_restore --schema-only -f - "$1") || return 1
    allowed=${PG_BACKUP_ATTOPTIONS_OK:-'SET \(pg_attver=[0-9]+\)'}
    printf '%s\n' "$schema" | PG_BACKUP_ATTOPTIONS_OK="$allowed" awk '
        BEGIN {
            identifier = "(\"([^\"\n]|\"\")+\"|[[:alnum:]_$]+)"
            prefix = "^ALTER TABLE (ONLY )?" identifier "(\\." identifier ")? ALTER COLUMN " identifier " "
            allowed = "^(" ENVIRON["PG_BACKUP_ATTOPTIONS_OK"] ");$"
        }
        match($0, prefix "SET \\(") {
            match($0, prefix)
            if (substr($0, RLENGTH + 1) !~ allowed) {
                target = substr($0, 1, RLENGTH - 1)
                sub(/^ALTER TABLE (ONLY )?/, "", target)
                print "ERRO: opção de coluna inesperada em " target
            }
        }
    '
}

backup() {
    stamp=$(date +%Y%m%d-%H%M)
    hour=${stamp#*-}
    hour=${hour%??}
    [ "${hour#0}" -ge "${PG_BACKUP_HOUR:-3}" ] || return 0

    for dump in "$backups"/agenteos-"${stamp%-*}"-*.dump; do
        [ ! -f "$dump" ] || return 0
    done

    if ! partial=$(mktemp "$backups/.parcial-XXXXXX"); then
        echo 'ERRO: não foi possível criar o arquivo parcial' >&2
        return 1
    fi
    if PGPASSWORD=$POSTGRES_PASSWORD PGOPTIONS='-c default_transaction_read_only=on' \
        pg_dump -Fc -h postgres -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f "$partial"; then
        if ! pg_restore --list "$partial" >/dev/null; then
            error='falha na validação com pg_restore --list'
        elif ! alerts=$(inspect_attoptions "$partial"); then
            error='falha ao inspecionar as opções de coluna'
        else
            if [ -n "$alerts" ]; then
                printf '%s\n' "$alerts" >&2
                touch "$backups/.alerta-attoptions" || echo 'ERRO: falha ao gravar o alerta de opções de coluna' >&2
            fi
            if mv -- "$partial" "$backups/agenteos-$stamp.dump"; then
                if ! prune; then
                    echo 'ERRO: falha na retenção local' >&2
                    return 1
                fi
                [ -z "$alerts" ]
                return $?
            fi
            error='falha ao publicar o dump validado'
        fi
    else
        error='falha no pg_dump'
    fi
    rm -f -- "$partial"
    echo "ERRO: $error" >&2
    return 1
}

while :; do
    status=0
    backup || status=$?
    [ "${PG_BACKUP_ONCE:-0}" != 1 ] || exit "$status"
    sleep 3600
done
