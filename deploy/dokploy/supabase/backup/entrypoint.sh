#!/usr/bin/env bash
set -euo pipefail
umask 077
export LC_ALL=C

if [[ "${1:-}" == agendado ]]; then
  # shellcheck source=/dev/null
  source /run/backup.env
fi

: "${BACKUP_AGE_RECIPIENT:?declare a chave pública age}"
: "${PGHOST:?declare o alias privado do banco}"
: "${PGPASSWORD:?declare a senha do banco}"

case "${1:-cron}" in
  cron)
    # O cron do Debian limpa o ambiente. As variáveis do job ficam em /run,
    # num arquivo 600 que o Bash carrega. O crontab só declara a agenda.
    for variavel in PGHOST PGUSER PGDATABASE PGPASSWORD BACKUP_AGE_RECIPIENT BACKUP_STORAGE_DIR BACKUP_WAHA; do
      printf 'export %s=%q\n' "$variavel" "${!variavel-}"
    done > /run/backup.env
    chmod 600 /run/backup.env
    printf '%s\n' '0 3 * * * /usr/local/bin/backup-dokploy agendado >>/proc/1/fd/1 2>>/proc/1/fd/2' | crontab -
    exec cron -f
    ;;
  agendado|agora) ;;
  *) printf 'Uso: backup-dokploy [cron|agora]\n' >&2; exit 1 ;;
esac

# Serializa a rotina diária e o serviço backup-agora. A pasta
# só fica visível como snapshot quando todos os arquivos já estão cifrados.
exec 9>/backups/.trava
flock -x 9
parcial="$(mktemp -d /backups/.parcial.XXXXXXXX)"
catalogo=""
trap 'rm -rf -- "$parcial"; if [[ -n "$catalogo" ]]; then rm -f -- "$catalogo"; fi' EXIT
trap 'exit 1' HUP INT TERM

dump_cifrado() {
  if ! PGDATABASE="$1" pg_dump --format=custom \
    | age -r "$BACKUP_AGE_RECIPIENT" > "$parcial/$2"; then
    printf '⛔ backup: falha no dump cifrado. Confira a conexão e a chave pública.\n' >&2
    exit 1
  fi
}

if [[ "${BACKUP_WAHA:-}" == 1 ]]; then
  # O NOWEB guarda a configuração e cada sessão em bancos próprios. O
  # catálogo é cifrado e os nomes dos arquivos não identificam as sessões.
  catalogo="$(mktemp /run/bancos.XXXXXXXX)"
  if ! psql -X -A -t -0 -v ON_ERROR_STOP=1 -c "
      select datname from pg_database
      where datallowconn and not datistemplate
        and (datname = current_database() or left(datname, 5) = 'waha_')
      order by datname;" > "$catalogo" || [[ ! -s "$catalogo" ]]; then
    printf '⛔ backup: não consegui listar os bancos do WAHA.\n' >&2
    exit 1
  fi
  indice=0
  while IFS= read -r -d '' banco; do
    indice=$((indice + 1))
    dump_cifrado "$banco" "banco-$indice.dump.age"
  done < "$catalogo"
  age -r "$BACKUP_AGE_RECIPIENT" < "$catalogo" > "$parcial/bancos.nul.age"
else
  dump_cifrado "$PGDATABASE" banco.dump.age
fi
if [[ -n "${BACKUP_STORAGE_DIR:-}" ]]; then
  if ! tar -C "$BACKUP_STORAGE_DIR" -czf - . \
    | age -r "$BACKUP_AGE_RECIPIENT" > "$parcial/storage.tar.gz.age"; then
    printf '⛔ backup: falha no arquivo cifrado do Storage.\n' >&2
    exit 1
  fi
fi
destino="/backups/snapshot-$(date -u +%Y%m%dT%H%M%S%NZ)"
mv -T -- "$parcial" "$destino"
snapshots=(/backups/snapshot-*)
while (( ${#snapshots[@]} > 7 )); do
  rm -rf -- "${snapshots[0]}"
  snapshots=("${snapshots[@]:1}")
done
printf '✓ backup cifrado completo em %s\n' "$destino"
