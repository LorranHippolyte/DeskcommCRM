#!/usr/bin/env bash
# Prepara o banco antes de app, worker e scheduler. O kit continua responsável
# pelo baseline e pelas retentativas. Pare o CRM antes de atualizar (runbook).
set -euo pipefail
SECONDS=0
umask 077

falhar() {
  printf '⛔ migrate: %s\n' "$*" >&2
  exit 1
}

if [[ -n "${OWNER_PASSWORD:-}" && -z "${OWNER_EMAIL:-}" ]]; then
  falhar "OWNER_PASSWORD foi declarada sem OWNER_EMAIL."
fi

# ── Pré-requisitos ──────────────────────────────────────────────────────────
falta=""
[ -n "${SUPABASE_DB_ADMIN_URL:-}" ] || falta="$falta SUPABASE_DB_ADMIN_URL"
[ -n "${AGENT_WORKER_DB_PASSWORD:-}" ] || falta="$falta AGENT_WORKER_DB_PASSWORD"
[ -n "${NUVEMSHOP_OAUTH_ENCRYPTION_KEY:-}" ] || falta="$falta NUVEMSHOP_OAUTH_ENCRYPTION_KEY"
[ -n "${CPF_ENCRYPTION_KEY:-}" ] || falta="$falta CPF_ENCRYPTION_KEY"
if [ -n "$falta" ]; then
  # As chaves de cifra NÃO são geradas aqui: o .env de um contêiner é efêmero, e
  # uma chave nova a cada deploy invalidaria tudo o que já foi cifrado.
  printf '⛔ migrate: faltam no env do Dokploy:%s\n' "$falta" >&2
  exit 1
fi

# shellcheck source=/dev/null
source /kit/_common.sh

if [[ "${SUPABASE_REF_IMPLANTADA:-}" != "$SUPABASE_REF" ]]; then
  falhar "SUPABASE_REF_IMPLANTADA diverge do kit ($SUPABASE_REF). Confira a ref do Compose do Supabase antes do deploy."
fi

# O libpq recebe só host, porta, banco e usuário no argv. O parser recebe a
# URI pelo env e decodifica cada campo depois de separar seus delimitadores.
conexao="$(python3 - <<'PY_URL'
import os
from urllib.parse import unquote, urlsplit

try:
    uri = os.environ["SUPABASE_DB_ADMIN_URL"]
    if any(ord(char) < 32 or ord(char) == 127 for char in uri):
        raise ValueError()
    url = urlsplit(uri)
    if url.scheme not in {"postgres", "postgresql"} or url.query or url.fragment:
        raise ValueError()
    campos = {
        "host": unquote(url.hostname or "", errors="strict"),
        "port": str(url.port or 5432),
        "dbname": unquote(url.path.removeprefix("/"), errors="strict"),
        "user": unquote(url.username or "", errors="strict"),
    }
    senha = unquote(url.password or "", errors="strict")
    if any(not valor or any(ord(c) < 32 or ord(c) == 127 for c in valor)
           for valor in [senha, *campos.values()]):
        raise ValueError()
except ValueError:
    raise SystemExit(1)

def conninfo(valor):
    return "'" + valor.replace("\\", "\\\\").replace("'", "\\'") + "'"

print(senha)
print(" ".join(f"{chave}={conninfo(valor)}" for chave, valor in campos.items()))
PY_URL
)" || falhar "SUPABASE_DB_ADMIN_URL inválida. Use uma URI direta do Postgres, sem opções de query."
export PGPASSWORD="${conexao%%$'\n'*}" PGCONNECT_TIMEOUT=5
DB_CONNINFO="${conexao#*$'\n'}"
unset conexao

url_do_schema() { printf '%s\n' "$DB_CONNINFO"; }

# No host, `pg_container [flags do docker] <imagem> <comando...>` roda o comando
# num contêiner efêmero. Aqui o psql já está na imagem e o baseline já está em
# /b.sql (Dockerfile): descarta as flags e a imagem, executa o resto.
pg_container() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -i|-t|-it|--rm) shift ;;
      -v|-e|--network|--env|--volume) shift 2 ;;
      -*) shift ;;
      *) shift; break ;;   # a imagem: o que vem depois é o comando
    esac
  done
  "$@"
}

# ── 1. O banco no ar ────────────────────────────────────────────────────────
ESPERA_DO_BANCO_S="${MIGRATE_ESPERA_DO_BANCO_S:-300}"
inicio="$(date +%s)"
until psql "$(url_do_schema)" -tAc 'select 1' >/dev/null 2>&1; do
  if [ "$(( $(date +%s) - inicio ))" -ge "$ESPERA_DO_BANCO_S" ]; then
    printf '⛔ migrate: o banco não aceitou conexão em %ss. Confira se o Supabase está no ar e a SUPABASE_DB_ADMIN_URL.\n' "$ESPERA_DO_BANCO_S" >&2
    exit 1
  fi
  sleep 5
done
c_grn "✓ banco aceitando conexão"

tem_tabelas="$(psql_run -Atc "
  select exists (
    select from pg_class
    where relnamespace = 'public'::regnamespace and relkind in ('r', 'p')
  );")" || falhar "não consegui consultar as tabelas de public."
if [[ "$tem_tabelas" == f && "${MIGRATE_INSTALACAO_NOVA:-}" != 1 ]]; then
  falhar "public está vazio. Confira se o volume correto do Supabase foi montado. MIGRATE_INSTALACAO_NOVA=1 só autoriza uma instalação nova."
fi

# Compare antes do baseline se as chaves já existem. Na semeadura, a trava
# mantém a conferência e a gravação no mesmo estado, inclusive em concorrência.
ensure_encryption_key() {
  psql_run -q -v semear="$1" >/dev/null 2>&1 <<'SQL'
\getenv nuvemshop NUVEMSHOP_OAUTH_ENCRYPTION_KEY
\getenv cpf CPF_ENCRYPTION_KEY
select (to_regclass('private.app_secrets') is not null) as tem_segredos \gset
begin;
\if :semear
  lock table private.app_secrets in share row exclusive mode;
  insert into private.app_secrets (name, value)
  values ('nuvemshop_oauth_key', :'nuvemshop'), ('cpf_key', :'cpf')
  on conflict (name) do nothing;
\endif
\if :tem_segredos
  select coalesce(bool_and(value is not distinct from esperada), true)
         and (not :semear or count(*) = 2) as iguais
    from (values ('nuvemshop_oauth_key', :'nuvemshop'), ('cpf_key', :'cpf')) as chaves(esperada_nome, esperada)
    join private.app_secrets on name = esperada_nome \gset
  \if :iguais
    commit;
  \else
    rollback;
    do $$ begin raise exception 'chaves divergentes'; end $$;
  \endif
\else
  commit;
\endif
SQL
}
ensure_encryption_key false || falhar "não consegui conferir as chaves de cifra existentes. Confira as chaves originais; nenhuma será substituída."

# ── 2. Extensões ────────────────────────────────────────────────────────────
psql "$(url_do_schema)" -v ON_ERROR_STOP=1 -q -c \
  "create extension if not exists vector with schema public; create extension if not exists citext with schema public; create extension if not exists pg_trgm with schema public;" \
  && c_grn "✓ extensões (vector, citext, pg_trgm)" \
  || c_ylw "⚠ não consegui criar as extensões — o baseline pode falhar abaixo."

# ── 3. Baseline ─────────────────────────────────────────────────────────────
LOG_DO_BANCO="$(mktemp)"
cabecalhos=""
trap 'rm -f "$LOG_DO_BANCO"; if [[ -n "$cabecalhos" ]]; then rm -f "$cabecalhos"; fi' EXIT
trap 'exit 1' HUP INT TERM

falhar_banco() {
  tail -n 200 "$LOG_DO_BANCO" >&2
  falhar "$*"
}

if reaplicar_baseline /b.sql "$LOG_DO_BANCO"; then
  c_grn "✓ baseline aplicado (passada $BASELINE_PASSADAS)"
else
  listar_erros_do_banco "$BASELINE_INESPERADO" 20 "    "
  relatar_modulos_suspensos "${APP_VERSION:-}" || true
  # Se houve interrupção do psql ou outro erro, o módulo suspenso não o encobre.
  if [[ -n "$BASELINE_INESPERADO" ]] &&
    ! grep -qvE 'psql:.*ERROR:[[:space:]]+modulo suspenso na atualizacao' <<< "$BASELINE_INESPERADO"; then
    c_ylw "⚠ módulo opcional suspenso; seguindo com o restante do CRM."
  else
    falhar_banco "o baseline não terminou limpo. Confira os erros acima antes de repetir."
  fi
fi

# ── 4. Regras de isolamento ─────────────────────────────────────────────────
# Porte do bloco "E AS REGRAS DE ISOLAMENTO SÃO CONFERIDAS" do
# hostgator-setup-kit/update.sh (o porquê de cada linha está lá). Vale a ÚLTIMA
# operação de cada regra no baseline; a comparação roda em ordem de bytes.
regras_no_banco() {
  psql_run -t -A -F'|' -c \
    "select p.polname, c.relname from pg_policy p join pg_class c on c.oid=p.polrelid
       join pg_namespace n on n.oid=c.relnamespace where n.nspname='public';" 2>>"$LOG_DO_BANCO" | LC_ALL=C sort -u
}
esperadas="$(awk '
  match($0, /drop policy if exists "?[a-zA-Z0-9_]+"? on public\.[a-zA-Z0-9_]+/) {
    linha = substr($0, RSTART, RLENGTH); acao = "drop"
  }
  match($0, /create policy "?[a-zA-Z0-9_]+"? on public\.[a-zA-Z0-9_]+/) {
    linha = substr($0, RSTART, RLENGTH); acao = "create"
  }
  acao != "" {
    gsub(/.*policy (if exists )?"?/, "", linha); gsub(/"? on public\./, "|", linha)
    estado[linha] = acao; acao = ""
  }
  END { for (k in estado) if (estado[k] == "create") print k }
' /b.sql | LC_ALL=C sort -u)"
tabelas="$(psql_run -t -A -c \
  "select relname from pg_class where relnamespace = 'public'::regnamespace and relkind in ('r', 'p');" \
  2>>"$LOG_DO_BANCO" | LC_ALL=C sort -u)" || falhar_banco "não consegui ler as tabelas para conferir as regras de isolamento."
if [ -n "$tabelas" ]; then
  esperadas="$(awk 'NR == FNR { existe[$0] = 1; next }
    { split($0, par, "[|]"); if (existe[par[2]]) print }' \
    <(printf '%s\n' "$tabelas") <(printf '%s\n' "$esperadas") | LC_ALL=C sort -u)"
fi
existentes="$(regras_no_banco)" || falhar_banco "não consegui ler as regras de isolamento."
faltando="$(LC_ALL=C comm -23 <(printf '%s\n' "$esperadas") <(printf '%s\n' "$existentes"))"
if [ -n "$faltando" ]; then
  c_ylw "⚠ faltaram regras de isolamento; recriando exatamente as que faltam…"
  recria="$(awk '
    NR == FNR { sub(/[ \t\r]+$/, "", $0); if ($0 != "") quero[$0] = 1; next }
    /create policy|drop policy if exists/ { buf = ""; coletando = 1 }
    coletando { buf = buf $0 "\n" }
    coletando && /;[ \t]*$/ {
      coletando = 0
      if (match(buf, /drop policy if exists "?[a-zA-Z0-9_]+"? on public\.[a-zA-Z0-9_]+/)) { k = substr(buf, RSTART, RLENGTH); acao = "drop" }
      else if (match(buf, /create policy "?[a-zA-Z0-9_]+"? on public\.[a-zA-Z0-9_]+/)) { k = substr(buf, RSTART, RLENGTH); acao = "create" }
      else next
      gsub(/.*policy (if exists )?"?/, "", k); gsub(/"? on public\./, "|", k)
      estado[k] = acao; if (acao == "create") texto[k] = buf
    }
    END { for (k in quero) if (estado[k] == "create") printf "%s", texto[k] }
  ' <(printf '%s\n' "$faltando") /b.sql)"
  [ -z "$recria" ] || printf '%s\n' "$recria" | psql_run >> "$LOG_DO_BANCO" 2>&1 || true
  existentes="$(regras_no_banco)" || falhar_banco "não consegui reler as regras de isolamento."
  faltando="$(LC_ALL=C comm -23 <(printf '%s\n' "$esperadas") <(printf '%s\n' "$existentes"))"
fi
if [[ -n "$faltando" ]]; then
  printf '%s\n' "$faltando" | sed 's/|/ na tabela /; s/^/   • /' >&2
  falhar_banco "regras de isolamento ausentes."
fi

sem_rls="$(psql_run -At <<'SQL'
select format('%I.%I', n.nspname, c.relname)
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public'
   and c.relkind in ('r', 'p')
   and not c.relrowsecurity
   and exists (
     select from (values ('anon'), ('authenticated')) as papeis(papel)
      where has_table_privilege(papel::name, c.oid, 'SELECT, INSERT, UPDATE, DELETE')
         or has_any_column_privilege(papel::name, c.oid, 'SELECT, INSERT, UPDATE')
   )
 order by c.relname;
SQL
)" || falhar_banco "não consegui conferir quais tabelas de public estão sem RLS."
if [[ -n "$sem_rls" ]]; then
  printf '%s\n' "$sem_rls" >&2
  falhar_banco "tabelas de public com acesso de anon ou authenticated estão sem RLS."
fi
c_grn "✓ regras de isolamento conferidas"

# Privilégios do papel dedicado, conforme docs/deploy-selfhost/README.md.
# O default ACL acompanha o dono do schema; o grant cobre o que já existia.
if ! psql_run -q >/dev/null 2>&1 <<'SQL'
\getenv senha AGENT_WORKER_DB_PASSWORD
begin;
select pg_advisory_xact_lock(hashtext('deskcomm:migrate:agent_worker'));
select 'create role agent_worker'
 where not exists (select from pg_roles where rolname = 'agent_worker') \gexec
-- Reaproveitar um papel com autoridade herdada invalidaria a separação.
do $$
begin
  if exists (
    select from pg_roles r
    where r.rolname = 'agent_worker'
      and (r.rolsuper or r.rolreplication or exists (select from pg_auth_members m where m.member = r.oid))
  ) then
    raise exception 'agent_worker tem privilégios incompatíveis';
  end if;
end
$$;
alter role agent_worker login bypassrls nocreatedb nocreaterole noinherit password :'senha';
revoke create on schema public from agent_worker;
revoke truncate, references, trigger, maintain on all tables in schema public from agent_worker;
revoke update on all sequences in schema public from agent_worker;
grant usage on schema public to agent_worker;
grant select, insert, update, delete on all tables in schema public to agent_worker;
grant usage, select on all sequences in schema public to agent_worker;
grant execute on all functions in schema public to agent_worker;
alter default privileges for role postgres in schema public grant execute on functions to agent_worker;
alter default privileges for role postgres in schema public grant usage, select on sequences to agent_worker;
alter default privileges for role postgres in schema public grant select, insert, update, delete on tables to agent_worker;
revoke update, delete, truncate on table public.api_audit_log from agent_worker;
commit;
SQL
then
  falhar "não consegui configurar agent_worker. Confira a conta dona do schema, a permissão para conceder BYPASSRLS e os privilégios de um papel preexistente."
fi

ensure_encryption_key true || falhar "não consegui semear ou conferir as chaves de cifra. Confira as chaves originais; nenhuma será substituída."
c_grn "✓ chaves de cifra conferidas"

# O marcador do bootstrap é histórico. Revogar o último admin não autoriza
# promover outro no próximo deploy. Se só o Auth ficou pronto, o retry o reusa.
if [[ -n "${OWNER_PASSWORD:-}" ]]; then
  ha_admin="$(psql_run -Atc 'select exists (select from public.platform_admins);')" \
    || falhar "não consegui consultar os admins da plataforma."
  if [[ "$ha_admin" == f ]]; then
    export APP_LOCALE="${APP_LOCALE:-pt-BR}" AI_PROVIDER="${AI_PROVIDER:-}"
    if [[ "$OWNER_EMAIL$OWNER_PASSWORD$APP_LOCALE" =~ [[:cntrl:]] ||
          ! "$OWNER_EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+$ ]]; then
      falhar "e-mail inicial inválido ou caractere de controle no bootstrap."
    fi
    OWNER_EMAIL="$(printf '%s' "$OWNER_EMAIL" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
    export OWNER_EMAIL
    mascarado="${OWNER_EMAIL:0:1}***@${OWNER_EMAIL#*@}"
    existe="$(psql_run -At 2>/dev/null <<'SQL'
\getenv email OWNER_EMAIL
select exists (select from auth.users where lower(email) = :'email');
SQL
)" || falhar "não consegui conferir o usuário inicial no Auth."
    if [[ "$existe" == f ]]; then
      base_auth=http://deskcomm-sb-auth:9999
      inicio=$SECONDS
      until curl -fsS -m 5 -o /dev/null "$base_auth/health" 2>/dev/null; do
        if (( SECONDS - inicio >= ESPERA_DO_BANCO_S )); then
          falhar "o Auth do Supabase não respondeu em ${ESPERA_DO_BANCO_S}s."
        fi
        sleep 5
      done

      : "${SUPABASE_SERVICE_ROLE_KEY:?SUPABASE_SERVICE_ROLE_KEY vazia para o bootstrap}"
      [[ ! "$SUPABASE_SERVICE_ROLE_KEY" =~ [[:cntrl:]] ]] || falhar "chave do Auth inválida."
      cabecalhos="$(mktemp)"
      printf '%s\n' "apikey: $SUPABASE_SERVICE_ROLE_KEY" \
        "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY" \
        "Content-Type: application/json" > "$cabecalhos"
      # Só o locale vai em --arg; e-mail e senha chegam ao jq pelo env.
      if ! codigo="$(jq -n --arg locale "$APP_LOCALE" \
        '{email: env.OWNER_EMAIL, password: env.OWNER_PASSWORD, email_confirm: true, user_metadata: {locale: $locale}}' \
        | curl -sS -m 30 -o /dev/null -w '%{http_code}' -H "@$cabecalhos" \
            --data-binary @- "$base_auth/admin/users")" || [[ "$codigo" != 2[0-9][0-9] ]]; then
        falhar "o Auth recusou a criação de $mascarado (HTTP ${codigo:-000})."
      fi
      rm -f "$cabecalhos"
      cabecalhos=""
    fi
    psql_run -q -f /migrate/dono.sql >/dev/null 2>&1 \
      || falhar "não consegui promover $mascarado."
    c_grn "✓ bootstrap de admin conferido ($mascarado)"
  else
    c_grn "• já há histórico em platform_admins; bootstrap pulado."
  fi
else
  c_grn "• sem OWNER_PASSWORD; bootstrap pulado."
fi

if [[ "${WAHA_WEBHOOK_REQUIRE_SIGNATURE:-}" == true ]]; then
  if assinatura_desligada="$(psql_run -Atc '
    select exists (
      select from public.platform_settings where exigir_assinatura_no_webhook is false
    );' 2>/dev/null)"; then
    if [[ "$assinatura_desligada" == t ]]; then
      instrucao='Religue “Exigir assinatura nas entregas do canal” em /admin/sistema.'
      if [[ "${WAHA_WEBHOOK_PERMITIR_SEM_ASSINATURA:-0}" != 1 ]]; then
        falhar "assinatura do webhook desativada em platform_settings. $instrucao"
      fi
      printf '⚠ migrate: assinatura do webhook desativada. Exceção autorizada por WAHA_WEBHOOK_PERMITIR_SEM_ASSINATURA=1. %s\n' "$instrucao" >&2
    fi
  else
    printf '⚠ migrate: não consegui conferir a assinatura do webhook em platform_settings. Confira em /admin/sistema.\n' >&2
  fi
fi

c_grn "✓ migrate concluído (${SECONDS}s)"
