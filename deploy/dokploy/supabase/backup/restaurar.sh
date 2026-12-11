#!/usr/bin/env bash
set -euo pipefail
umask 077
export LC_ALL=C PGCONNECT_TIMEOUT=5

falhar() {
  printf '⛔ restaurar: %s\n' "$*" >&2
  exit 1
}

[[ -n "${RESTAURAR_SNAPSHOT:-}" ]] || falhar "preencha RESTAURAR_SNAPSHOT no Environment."
[[ "$RESTAURAR_SNAPSHOT" =~ ^snapshot-[a-zA-Z0-9_-]+$ ]] \
  || falhar "RESTAURAR_SNAPSHOT deve ser o nome de um diretório de backup snapshot-…"
[[ -n "${RESTAURAR_AGE_IDENTITY:-}" ]] || falhar "preencha RESTAURAR_AGE_IDENTITY no Environment."
[[ "$RESTAURAR_AGE_IDENTITY" =~ ^AGE-SECRET-KEY-1[0-9A-Z]+$ ]] \
  || falhar "RESTAURAR_AGE_IDENTITY deve conter uma única linha de chave privada age."
origem=/backups
[[ -z "${RESTAURAR_VOLUME:-}" ]] || origem=/restauro
snapshot="$origem/$RESTAURAR_SNAPSHOT"
[[ -d "$snapshot" ]] || falhar "snapshot $RESTAURAR_SNAPSHOT ausente em $origem."

temporarios="$(mktemp -d /run/restaurar.XXXXXXXX)"
trap 'rm -rf -- "$temporarios"' EXIT
trap 'exit 1' HUP INT TERM
printf '%s\n' "$RESTAURAR_AGE_IDENTITY" > "$temporarios/identidade"
unset RESTAURAR_AGE_IDENTITY

decifrar() {
  age -d -i "$temporarios/identidade" < "$snapshot/$1"
}

# O leitor pode encerrar no fim do catálogo. Drene o restante para que age
# autentique o arquivo inteiro, mesmo quando pg_restore só inspeciona o TOC.
listar_dump() {
  local resultado=0
  pg_restore --list || resultado=$?
  cat >/dev/null
  return "$resultado"
}

inventariar() {
  [[ -f "$snapshot/$1" ]] || falhar "arquivo $1 ausente no snapshot."
  if ! decifrar "$1" | listar_dump > "$temporarios/toc"; then
    falhar "não consegui conferir $1. Verifique a chave e a integridade da cópia."
  fi
}

c_ok() { printf '✓ restaurar: %s\n' "$*"; }

psql_seguro() {
  psql -X -w -v ON_ERROR_STOP=1 "$@"
}

abortar_carga() {
  printf '\n%s\n' "DO \$\$ BEGIN RAISE EXCEPTION 'restauração abortada: produtor falhou'; END \$\$;"
  # Se o SQL parou no meio de um COPY, o erro acima pode virar dado. A saída
  # do produtor continua sendo falha e o EOF encerra a sessão sem COMMIT.
  return 1
}

conferir_vazio() {
  local banco="$1" consulta="$2" total
  total="$(PGDATABASE="$banco" psql_seguro -Atc "$consulta")" \
    || falhar "não consegui conferir se o banco de destino está vazio."
  [[ "$total" =~ ^[0-9]+$ ]] || falhar "contagem inválida no banco de destino."
  if [[ "$total" != 0 ]]; then
    [[ "${RESTAURAR_SOBRE_BANCO_EXISTENTE:-0}" == 1 ]] \
      || falhar "o destino já contém $total objeto(s). Use um banco novo, antes do migrate."
    printf '⚠ restaurar: exceção autorizada para destino com %s objeto(s).\n' "$total" >&2
  fi
}

carregar() {
  local arquivo="$1"
  shift
  # pg_restore -d controla seu próprio COMMIT. O psql só recebe COMMIT após
  # o pg_restore e o age terminarem com sucesso (pipefail).
  if ! {
    printf '%s\n' 'BEGIN;'
    if decifrar "$arquivo" | pg_restore --clean --if-exists "$@" -f -; then
      printf '\n%s\n' 'COMMIT;'
    else
      abortar_carga
    fi
  } | psql_seguro -q >/dev/null; then
    falhar "falha ao carregar $arquivo. Mantenha os consumidores parados e confira o destino."
  fi
}

restaurar_waha() {
  local principal="$PGDATABASE" banco conhecidos indice=0 total
  local bancos=()
  local consulta="select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where c.relkind in ('r','p','v','m','S','f') and n.nspname !~ '^pg_' and n.nspname <> 'information_schema';"
  decifrar bancos.nul.age > "$temporarios/bancos" || falhar "não consegui decifrar bancos.nul.age."
  : > "$temporarios/catalogo-validado"
  local achou_principal=0
  while IFS= read -r -d '' banco; do
    [[ "$banco" == "$principal" || "$banco" =~ ^waha_[a-zA-Z0-9_.-]+$ ]] \
      || falhar "nome de banco inválido no catálogo do WAHA."
    if grep -zFxq -- "$banco" "$temporarios/catalogo-validado"; then
      falhar "banco duplicado no catálogo do WAHA."
    fi
    [[ "$banco" != "$principal" ]] || achou_principal=1
    bancos+=("$banco")
    printf '%s\0' "$banco" >> "$temporarios/catalogo-validado"
    indice=$((indice + 1))
    inventariar "banco-$indice.dump.age"
  done < "$temporarios/bancos"
  [[ "$achou_principal" == 1 ]] && cmp -s "$temporarios/bancos" "$temporarios/catalogo-validado" \
    || falhar "catálogo do WAHA incompleto ou sem o banco de configuração."

  conhecidos="$(psql_seguro -Atc "
    select datname from pg_database where datallowconn and not datistemplate
      and (datname = current_database() or left(datname, 5) = 'waha_');")" \
    || falhar "não consegui listar os bancos do destino WAHA."
  while IFS= read -r banco; do
    conferir_vazio "$banco" "$consulta"
  done <<< "$conhecidos"

  indice=0
  for banco in "${bancos[@]}"; do
    if ! grep -Fxq -- "$banco" <<< "$conhecidos"; then
      createdb -w --maintenance-db="$principal" -- "$banco" \
        || falhar "não consegui criar um banco ausente do WAHA."
    fi
    indice=$((indice + 1))
    PGDATABASE="$banco" carregar "banco-$indice.dump.age" --no-owner --no-privileges
    total="$(PGDATABASE="$banco" psql_seguro -Atc "$consulta")" \
      || falhar "não consegui conferir um banco restaurado do WAHA."
    printf '✓ WAHA: banco #%s restaurado, %s objeto(s).\n' "$indice" "$total"
  done
}

restaurar_supabase() {
  # Método do kit (hostgator-setup-kit/restore.sh): a estrutura vem do próprio
  # destino (Auth, Storage e Realtime da mesma ref, e o baseline pelo migrate
  # do CRM, rodado antes com MIGRATE_INSTALACAO_NOVA=1). Daqui só entram os
  # DADOS de public, private, auth e storage, numa transação, com triggers e FKs
  # desligados pela sessão (session_replication_role). Restaurar a estrutura por
  # cima de schemas que o Supabase gerencia quebra (partições do realtime,
  # dependências de extensão), e o schema realtime só guarda broadcast efêmero.
  local esquemas='public|private|auth|storage' usuarios arquivos
  psql_seguro -Atc "select 'public.organizations'::regclass" >/dev/null 2>&1 \
    || falhar "o destino ainda não tem o baseline. Rode antes o migrate do CRM com MIGRATE_INSTALACAO_NOVA=1."
  usuarios="$(psql_seguro -Atc 'select count(*) from auth.users')" \
    || falhar "não consegui conferir auth.users no destino."
  if [[ "$usuarios" != 0 ]]; then
    [[ "${RESTAURAR_SOBRE_BANCO_EXISTENTE:-0}" == 1 ]] \
      || falhar "o destino já tem $usuarios usuário(s) no Auth. Use um destino novo."
    printf '⚠ restaurar: exceção autorizada para destino com %s usuário(s).\n' "$usuarios" >&2
  fi

  inventariar banco.dump.age
  [[ -f "$snapshot/storage.tar.gz.age" ]] || falhar "storage.tar.gz.age ausente no snapshot."
  arquivos="$(find /storage -mindepth 1 -type f -print -quit)" \
    || falhar "não consegui conferir o volume do Storage."
  [[ -z "$arquivos" ]] \
    || falhar "o volume do Storage já contém arquivos (pastas vazias, como a stub do Storage novo, são aceitas). Use um volume novo."
  if ! decifrar storage.tar.gz.age | tar -tvzf - | awk '
    /^[d-]/ && sub(/^[^ ]+ +[^ ]+ +[0-9]+ +[^ ]+ +[^ ]+ +/, "") {
      if ($0 == "" || $0 ~ /^\// || $0 ~ /(^|\/)\.\.(\/|$)/) invalido = 1
      next
    }
    { invalido = 1 }
    END { exit invalido || NR == 0 }
  '; then
    falhar "tar do Storage inválido, corrompido ou com entradas inseguras."
  fi

  # Só TABLE DATA e SEQUENCE SET dos quatro schemas.
  grep -E "^[0-9]+; [0-9]+ [0-9]+ (TABLE DATA|SEQUENCE SET) ($esquemas) " "$temporarios/toc" \
    > "$temporarios/dados.toc" || falhar "o snapshot não tem dados de $esquemas."
  # TRUNCATE nominal (sem CASCADE) de cada tabela que o snapshot traz: limpa as
  # seeds do destino novo antes da carga, na mesma transação.
  awk '$4 == "TABLE" && $5 == "DATA" { printf "%s\"%s\".\"%s\"", (n++ ? ", " : ""), $6, $7 }' \
    "$temporarios/dados.toc" > "$temporarios/tabelas"
  [[ -s "$temporarios/tabelas" ]] || falhar "não encontrei tabelas no inventário do snapshot."

  if ! decifrar storage.tar.gz.age | tar -xzf - -C /storage; then
    falhar "a extração do Storage falhou antes da carga no banco. Use um volume novo para repetir."
  fi

  # setval não volta no rollback. O destino é novo e descartável em caso de falha.
  if ! {
    printf '%s\n' 'BEGIN;' 'SET LOCAL session_replication_role = replica;'
    printf 'TRUNCATE %s;\n' "$(cat "$temporarios/tabelas")"
    if decifrar banco.dump.age | pg_restore --data-only --no-owner --no-privileges \
      --use-list="$temporarios/dados.toc" -f -; then
      printf '\n%s\n' 'COMMIT;'
    else
      abortar_carga
    fi
  } | psql_seguro -q >/dev/null; then
    falhar "falha ao carregar os dados de banco.dump.age. Confira a versão do destino e use volumes novos para repetir."
  fi
  c_ok "dados de $esquemas carregados"

  psql_seguro -c "
    select (select count(*) from pg_tables where schemaname = 'public') as tabelas_public,
           (select count(*) from auth.users) as usuarios_auth,
           (select count(*) from public.organizations) as organizacoes,
           (select count(*) from storage.objects) as objetos_storage;"
}

if [[ "${BACKUP_WAHA:-}" == 1 ]]; then
  restaurar_waha
else
  restaurar_supabase
fi
printf '✓ restauração concluída em %ss. Compare as contagens com a origem.\n' "$SECONDS"
