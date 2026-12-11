#!/usr/bin/env bash
# DeskcommCRM — serviço `migrate` (deploy por Dokploy, docker-compose.dokploy.yml).
#
# Roda uma vez a cada deploy, ANTES do app, do worker e do scheduler (eles
# dependem dele com `service_completed_successfully`). Faz no banco o que o
# `install.sh` e o `update.sh` fazem quando rodam no host, que numa VPS gerida
# pelo Dokploy não podem rodar (nada de script, cron ou `docker run` fora do
# compose gerenciado):
#
#   1. espera o banco aceitar conexão;
#   2. cria as extensões (vector, citext, pg_trgm);
#   3. reaplica o baseline com `reaplicar_baseline` do kit (até 3 passadas, erros
#      benignos tolerados, disputa e conexão curadas com nova passada). As
#      migrations novas já vêm espelhadas no fim do baseline: `supabase/migrations/`
#      NÃO se aplica de novo;
#   4. confere as regras de isolamento (RLS) e recria as que faltarem; se alguma
#      continuar faltando, FALHA — e o app não sobe sobre um banco que nega
#      leitura em silêncio;
#   5. semeia as chaves de cifra em private.app_secrets (`ensure_encryption_key`);
#   6. cria e promove o primeiro admin, só enquanto OWNER_PASSWORD estiver no env.
#
# O código do banco é o do kit: este arquivo carrega `hostgator-setup-kit/_common.sh`
# e troca SÓ o `pg_container` (que no host abre um `docker run postgres` efêmero)
# por um psql local. O passo 4 é porte do bloco inline do update.sh, que não é
# função; a origem está citada nele.
#
# Diferença conhecida em relação ao update.sh: o kit pausa app, worker e
# scheduler antes do baseline (`pausar_o_que_fala_com_o_banco`), e isso exige o
# socket do Docker, proibido aqui. Num redeploy o app antigo segue no ar até o
# compose recriá-lo, e a disputa que isso pode gerar é exatamente o que as
# passadas do `reaplicar_baseline` curam.
set -euo pipefail

# ── Pré-requisitos ──────────────────────────────────────────────────────────
falta=""
[ -n "${SUPABASE_DB_ADMIN_URL:-}${SUPABASE_DB_URL:-}" ] || falta="$falta SUPABASE_DB_URL"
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
    printf '⛔ migrate: o banco não aceitou conexão em %ss. Confira se o Supabase está no ar e a SUPABASE_DB_URL.\n' "$ESPERA_DO_BANCO_S" >&2
    exit 1
  fi
  sleep 5
done
c_grn "✓ banco aceitando conexão"

# ── 2. Extensões ────────────────────────────────────────────────────────────
psql "$(url_do_schema)" -v ON_ERROR_STOP=1 -q -c \
  "create extension if not exists vector with schema public; create extension if not exists citext with schema public; create extension if not exists pg_trgm with schema public;" \
  && c_grn "✓ extensões (vector, citext, pg_trgm)" \
  || c_ylw "⚠ não consegui criar as extensões — o baseline pode falhar abaixo."

# ── 3. Baseline ─────────────────────────────────────────────────────────────
LOG_DO_BANCO=/tmp/deskcomm-banco.log
if reaplicar_baseline /b.sql "$LOG_DO_BANCO"; then
  c_grn "✓ baseline aplicado (passada $BASELINE_PASSADAS)"
else
  restante="$(printf '%s\n' "$BASELINE_INESPERADO" | grep -viE "$BASELINE_ERROS_DE_DISPUTA" || true)"
  c_ylw "⚠ o banco não terminou limpo depois de $BASELINE_PASSADAS passada(s):"
  listar_erros_do_banco "$BASELINE_INESPERADO" 20 "    "
  relatar_modulos_suspensos "${APP_VERSION:-}" || true
  if [ -n "$restante" ]; then
    printf '⛔ migrate: há erros que repetir não cura (permissão ou dado). O deploy para aqui.\n' >&2
    exit 1
  fi
  printf '⛔ migrate: o banco seguiu ocupado ou fora de alcance. Redeploye num horário de pouco movimento.\n' >&2
  exit 1
fi

# ── 4. Regras de isolamento ─────────────────────────────────────────────────
# Porte do bloco "E AS REGRAS DE ISOLAMENTO SÃO CONFERIDAS" do
# hostgator-setup-kit/update.sh (o porquê de cada linha está lá). Vale a ÚLTIMA
# operação de cada regra no baseline; a comparação roda em ordem de bytes.
regras_no_banco() {
  psql "$(url_do_schema)" -t -A -F'|' -c \
    "select p.polname, c.relname from pg_policy p join pg_class c on c.oid=p.polrelid
       join pg_namespace n on n.oid=c.relnamespace where n.nspname='public';" 2>/dev/null | LC_ALL=C sort -u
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
tabelas="$(psql "$(url_do_schema)" -t -A -c \
  "select c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public';" \
  2>/dev/null | LC_ALL=C sort -u)"
if [ -n "$tabelas" ]; then
  esperadas="$(awk 'NR == FNR { existe[$0] = 1; next }
    { split($0, par, "[|]"); if (existe[par[2]]) print }' \
    <(printf '%s\n' "$tabelas") <(printf '%s\n' "$esperadas") | LC_ALL=C sort -u)"
fi
faltando="$(LC_ALL=C comm -23 <(printf '%s\n' "$esperadas") <(regras_no_banco) || true)"
if [ -n "$faltando" ]; then
  c_ylw "⚠ faltaram regras de isolamento; recriando exatamente as que faltam…"
  faltam_arq=/tmp/deskcomm-regras-faltando.txt
  printf '%s\n' "$faltando" > "$faltam_arq"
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
  ' "$faltam_arq" /b.sql)"
  [ -z "$recria" ] || printf '%s\n' "$recria" | psql "$(url_do_schema)" >> "$LOG_DO_BANCO" 2>&1 || true
  rm -f "$faltam_arq"
  faltando="$(LC_ALL=C comm -23 <(printf '%s\n' "$esperadas") <(regras_no_banco) || true)"
fi
if [ -n "$faltando" ]; then
  c_red "⛔ REGRAS DE ISOLAMENTO AUSENTES — o app não sobe sobre este banco:"
  printf '%s\n' "$faltando" | sed 's/|/ na tabela /; s/^/   • /' | head -20
  exit 1
fi
c_grn "✓ regras de isolamento conferidas ($(printf '%s\n' "$esperadas" | grep -c .) declaradas, todas no lugar)"

# ── 5. Chaves de cifra ──────────────────────────────────────────────────────
# Com as duas chaves no env (conferido no topo), a função só semeia o banco: o
# arquivo que ela leria ou completaria é /dev/null.
ensure_encryption_key /dev/null
# No host, a falha ao semear só avisa (o próximo update.sh tenta de novo). Aqui o
# próximo deploy é que tentaria, e até lá webhook e CPF seriam salvos sem cifra:
# o deploy para.
chaves="$(psql "$(url_do_schema)" -tAc \
  "select count(*) from private.app_secrets where name in ('nuvemshop_oauth_key','cpf_key') and coalesce(value,'') <> ''" 2>/dev/null || true)"
if [ "$chaves" != "2" ]; then
  printf '⛔ migrate: as chaves de cifra não ficaram em private.app_secrets.\n' >&2
  exit 1
fi

# ── 6. Primeiro admin ───────────────────────────────────────────────────────
# Só enquanto OWNER_PASSWORD estiver no env do Dokploy. Depois do primeiro
# login a senha é trocada e a variável sai do env; os próximos deploys pulam
# este passo.
if [ -n "${OWNER_EMAIL:-}" ] && [ -n "${OWNER_PASSWORD:-}" ]; then
  base_auth="${SUPABASE_INTERNAL_URL:?SUPABASE_INTERNAL_URL vazio: o migrate precisa da URL interna do gateway do Supabase}"
  : "${SUPABASE_SERVICE_ROLE_KEY:?SUPABASE_SERVICE_ROLE_KEY vazio}"
  inicio="$(date +%s)"
  until curl -fsS -o /dev/null "${base_auth%/}/auth/v1/health" -H "apikey: ${SUPABASE_SERVICE_ROLE_KEY}"; do
    if [ "$(( $(date +%s) - inicio ))" -ge "$ESPERA_DO_BANCO_S" ]; then
      printf '⛔ migrate: o Auth do Supabase não respondeu em %ss (%s).\n' "$ESPERA_DO_BANCO_S" "$base_auth" >&2
      exit 1
    fi
    sleep 5
  done
  existe="$(psql "$(url_do_schema)" -tAc "select 1 from auth.users where email = '$(printf '%s' "$OWNER_EMAIL" | sed "s/'/''/g")'" 2>/dev/null || true)"
  acao="já existia; vínculo de admin conferido"
  if [ "$existe" != "1" ]; then
    acao="criado e promovido"
    # O corpo vai por stdin (`-d @-`), montado com printf %s: a senha nunca
    # aparece na linha de comando do processo.
    printf '{"email":%s,"password":%s,"email_confirm":true,"user_metadata":{"locale":%s}}' \
      "$(printf '%s' "$OWNER_EMAIL" | sed 's/\\/\\\\/g; s/"/\\"/g; s/^/"/; s/$/"/')" \
      "$(printf '%s' "$OWNER_PASSWORD" | sed 's/\\/\\\\/g; s/"/\\"/g; s/^/"/; s/$/"/')" \
      "\"${APP_LOCALE:-pt-BR}\"" \
    | curl -fsS -o /dev/null -X POST "${base_auth%/}/auth/v1/admin/users" \
        -H "apikey: ${SUPABASE_SERVICE_ROLE_KEY}" \
        -H "Authorization: Bearer ${SUPABASE_SERVICE_ROLE_KEY}" \
        -H "Content-Type: application/json" \
        -d @- \
      || { printf '⛔ migrate: o Auth recusou a criação do admin %s.\n' "$OWNER_EMAIL" >&2; exit 1; }
  fi
  psql "$(url_do_schema)" -v ON_ERROR_STOP=1 -q \
    -v owner_email="$OWNER_EMAIL" -v app_locale="${APP_LOCALE:-pt-BR}" -v ai_provider="${AI_PROVIDER:-}" \
    -f /migrate/dono.sql >/dev/null \
    && c_grn "✓ admin ${OWNER_EMAIL}: ${acao}" \
    || { printf '⛔ migrate: não consegui promover o admin %s.\n' "$OWNER_EMAIL" >&2; exit 1; }
else
  c_grn "• sem OWNER_PASSWORD no env: criação do admin pulada (esperado depois do primeiro deploy)"
fi

c_grn "✓ migrate concluído"
