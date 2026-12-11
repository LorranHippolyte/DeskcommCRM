#!/usr/bin/env bash
# Gera os três arquivos de ambiente do Dokploy, com permissão 600. Rode apenas
# na instalação e guarde os arquivos no cofre. As chaves de cifra, o JWT e as
# senhas do banco existentes devem ser preservados em atualizações/restauros.
set -euo pipefail

saida="${1:?uso: DOMAIN=... WAHA_DOMAIN=... OWNER_EMAIL=... bash gerar-env.sh <pasta-de-saida>}"
: "${DOMAIN:?defina DOMAIN}"
: "${WAHA_DOMAIN:?defina WAHA_DOMAIN}"
: "${OWNER_EMAIL:?defina OWNER_EMAIL}"
DESKCOMM_INSTANCIA="${DESKCOMM_INSTANCIA:-deskcomm}"
TRAEFIK_NETWORK="${TRAEFIK_NETWORK:-dokploy-network}"

falhar() { printf '⛔ %s\n' "$*" >&2; exit 1; }

for programa in openssl htpasswd; do
  command -v "$programa" >/dev/null || falhar "$programa não encontrado."
done
[[ "$OWNER_EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+$ && ! "$OWNER_EMAIL" =~ [[:cntrl:]] ]] \
  || falhar "OWNER_EMAIL inválido."
# Aspa simples e barra invertida interferem no formato literal do dotenv.
case "$OWNER_EMAIL" in
  *"'"*|*\\*) falhar "OWNER_EMAIL contém caractere incompatível com o Environment do Dokploy." ;;
esac
OWNER_EMAIL="$(printf '%s' "$OWNER_EMAIL" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
for dominio in "$DOMAIN" "$WAHA_DOMAIN"; do
  [[ "$dominio" =~ ^[a-zA-Z0-9.-]+$ ]] || falhar "declare domínios sem protocolo, porta ou caminho."
done
[[ "$DOMAIN" != "$WAHA_DOMAIN" ]] || falhar "DOMAIN e WAHA_DOMAIN devem apontar para subdomínios distintos."
[[ "$DESKCOMM_INSTANCIA" =~ ^[a-z0-9][a-z0-9-]*$ ]] || falhar "DESKCOMM_INSTANCIA aceita minúsculas, números e hífens."
[[ "$TRAEFIK_NETWORK" =~ ^[a-zA-Z0-9_.-]+$ ]] || falhar "TRAEFIK_NETWORK inválida."
[[ -z "${BACKUP_AGE_RECIPIENT:-}" || "$BACKUP_AGE_RECIPIENT" =~ ^age1[0-9a-z]+$ ]] \
  || falhar "use somente o destinatário público age (prefixo age1)."

umask 077
mkdir -p "$saida"
if command -v git >/dev/null &&
   [[ "$(git -C "$saida" rev-parse --is-inside-work-tree 2>/dev/null)" == true ]]; then
  falhar "a pasta de saída fica dentro de uma working tree Git. Use uma pasta fora do repositório."
fi
# Noclobber também recusa corrida com outra execução e links simbólicos.
set -C
for arquivo in supabase.env crm.env waha.env; do
  [[ ! -e "$saida/$arquivo" && ! -L "$saida/$arquivo" ]] \
    || falhar "a pasta de saída já tem um dos arquivos de ambiente."
done

hex() { openssl rand -hex "${1:-32}"; }
b64() { openssl rand -base64 "${1:-32}" | tr -d '\n'; }
b64url() { openssl enc -base64 -A | tr '+/' '-_' | tr -d '='; }

jwt_secret="$(openssl rand -base64 30 | tr -d '\n')"
token() {  # token <role>
  local agora fim cab corpo assinado
  agora="$(date +%s)"; fim=$(( agora + 5 * 3600 * 24 * 365 ))
  cab="$(printf '%s' '{"alg":"HS256","typ":"JWT"}' | b64url)"
  corpo="$(printf '{"role":"%s","iss":"supabase","iat":%s,"exp":%s}' "$1" "$agora" "$fim" | b64url)"
  assinado="${cab}.${corpo}"
  printf '%s.%s' "$assinado" "$(printf '%s' "$assinado" | openssl dgst -binary -sha256 -hmac "$jwt_secret" | b64url)"
}

vapid() {
  local pem der
  pem="$(openssl ecparam -name prime256v1 -genkey -noout 2>/dev/null)"
  der="$(mktemp)"; trap 'rm -f "$der"' RETURN
  printf '%s\n' "$pem" | openssl ec -outform DER -out "$der" 2>/dev/null
  printf '%s %s\n' "$(tail -c 65 "$der" | b64url)" "$(head -c 39 "$der" | tail -c 32 | b64url)"
}

anon="$(token anon)"
service="$(token service_role)"
pg_password="$(hex 16)"
worker_password="$(hex 16)"
read -r vapid_pub vapid_priv < <(vapid)
[ "${#vapid_pub}" -eq 87 ] && [ "${#vapid_priv}" -eq 43 ] || { echo "⛔ par VAPID inválido" >&2; exit 1; }
waha_key="$(hex)"
waha_hmac="$(hex)"
waha_pg_password="$(hex 16)"
waha_painel_password="$(hex 16)"
# Uma requisição HTTP tem um Authorization. O mesmo par passa pelo Traefik
# e pela autenticação nativa, sem remover o header no proxy.
waha_basicauth="$(printf '%s\n' "$waha_painel_password" | htpasswd -niB operador)"
waha_key_hash="$(printf '%s' "$waha_key" | openssl dgst -sha512 -hex | awk '{print $NF}')"
srh_token="$(hex)"
owner_password="$(hex 16)"

cat > "$saida/supabase.env" <<EOF
DOMAIN=$DOMAIN
TRAEFIK_NETWORK=$TRAEFIK_NETWORK
DESKCOMM_INSTANCIA=$DESKCOMM_INSTANCIA
POSTGRES_PASSWORD=$pg_password
JWT_SECRET=$jwt_secret
ANON_KEY=$anon
SERVICE_ROLE_KEY=$service
SECRET_KEY_BASE=$(b64 48)
REALTIME_DB_ENC_KEY=$(hex 8)
PG_META_CRYPTO_KEY=$(b64 24)
S3_PROTOCOL_ACCESS_KEY_ID=$(hex 16)
S3_PROTOCOL_ACCESS_KEY_SECRET=$(hex 32)
BACKUP_AGE_RECIPIENT=${BACKUP_AGE_RECIPIENT:-}
GOTRUE_RATE_LIMIT_HEADER=X-Forwarded-For
STUDIO_LOCAL_PORT=54323
DISABLE_SIGNUP=true
SMTP_ADMIN_EMAIL=
SMTP_HOST=
SMTP_PORT=587
SMTP_USER=
SMTP_PASS=
SMTP_SENDER_NAME=DeskcommCRM
EOF

cat > "$saida/crm.env" <<EOF
DESKCOMM_VERSION=1.144.0
DESKCOMM_APP_DIGEST=sha256:243c8cf8840544ce6a83fc64fe3ba1aada497b4922a0d4eb173030d636fb04b8
DESKCOMM_WORKER_DIGEST=sha256:528f33c95b941238b4cbc400291999320b66be7df4cbcc8829a8337e85fff065
DESKCOMM_SCHEDULER_DIGEST=sha256:bf92a0b4d65dcc5ee31fa8a6d3c8d48973bb84a27e48854776ac330c44fa2e8e
SUPABASE_REF_IMPLANTADA=self-hosted/v0.8.1
MIGRATE_INSTALACAO_NOVA=1
DOMAIN=$DOMAIN
TRAEFIK_NETWORK=$TRAEFIK_NETWORK
DESKCOMM_INSTANCIA=$DESKCOMM_INSTANCIA
TRAEFIK_ROTA=$DESKCOMM_INSTANCIA
REVERSE_PROXY=traefik
ACME_EMAIL=
NEXT_PUBLIC_APP_URL=https://$DOMAIN
NEXT_PUBLIC_ADMIN_URL=https://$DOMAIN
NEXT_PUBLIC_SUPABASE_URL=https://$DOMAIN
NEXT_PUBLIC_SUPABASE_ANON_KEY=$anon
SUPABASE_SERVICE_ROLE_KEY=$service
SUPABASE_INTERNAL_URL=http://deskcomm-sb-envoy:8000
SUPABASE_SERVER_URL=http://deskcomm-sb-envoy:8000
SUPABASE_DB_ADMIN_URL=postgresql://postgres:$pg_password@deskcomm-sb-db:5432/postgres
SUPABASE_DB_URL=postgresql://agent_worker:$worker_password@deskcomm-sb-db:5432/postgres
AGENT_WORKER_DB_PASSWORD=$worker_password
NODE_ENV=production
APP_NAME=DeskcommCRM
APP_LOCALE=pt-BR
SIGNUP_MODE=so_convite
SENTRY_DSN=off
COMPOSE_PROFILES=
INTERNAL_SECRET=$(hex)
INTERNAL_CRON_SECRET=$(hex)
TENANT_PROVISIONING_SECRET=$(hex)
NUVEMSHOP_ENABLED=false
NUVEMSHOP_OAUTH_ENCRYPTION_KEY=$(hex)
CPF_ENCRYPTION_KEY=$(b64)
AI_CRED_AES_KEY=$(b64)
WAHA_BYO_ENCRYPTION_KEY=$(b64)
IMPERSONATE_COOKIE_SECRET=$(hex)
LGPD_SIGNING_KEY=$(hex)
WAHA_API_BASE_URL=http://genesis-waha:3000
WAHA_WEBHOOK_BASE_URL=http://$DESKCOMM_INSTANCIA-app:3000
WAHA_WEBHOOK_REQUIRE_SIGNATURE=true
WAHA_API_KEY=$waha_key
# O Compose interpola o arquivo base antes de desativar o WAHA embutido.
WAHA_API_KEY_SHA512=
WAHA_HMAC_SECRET=$waha_hmac
SRH_TOKEN=$srh_token
UPSTASH_REDIS_REST_URL=http://deskcomm-srh:80
UPSTASH_REDIS_REST_TOKEN=$srh_token
VAPID_PUBLIC_KEY=$vapid_pub
VAPID_PRIVATE_KEY=$vapid_priv
OWNER_EMAIL='$OWNER_EMAIL'
OWNER_PASSWORD=$owner_password
AI_PROVIDER=
ANTHROPIC_API_KEY=
OPENROUTER_API_KEY=
OPENAI_API_KEY=
EOF

cat > "$saida/waha.env" <<EOF
WAHA_DOMAIN=$WAHA_DOMAIN
TRAEFIK_NETWORK=$TRAEFIK_NETWORK
DESKCOMM_INSTANCIA=$DESKCOMM_INSTANCIA
WAHA_API_KEY=sha512:$waha_key_hash
WAHA_HMAC_SECRET=$waha_hmac
WAHA_DB_PASSWORD=$waha_pg_password
WAHA_DB_VOLUME=waha_db_data
WAHA_DASHBOARD_USERNAME=operador
WAHA_DASHBOARD_PASSWORD=$waha_painel_password
WHATSAPP_SWAGGER_USERNAME=operador
WHATSAPP_SWAGGER_PASSWORD=$waha_painel_password
WAHA_PAINEL_BASICAUTH='$waha_basicauth'
BACKUP_AGE_RECIPIENT=${BACKUP_AGE_RECIPIENT:-}
EOF

chmod 600 "$saida/supabase.env" "$saida/crm.env" "$saida/waha.env"
printf '✓ gerados waha.env, supabase.env e crm.env com permissão 600.\n'
printf '  Após o primeiro acesso, apague OWNER_PASSWORD e MIGRATE_INSTALACAO_NOVA do Dokploy.\n'
