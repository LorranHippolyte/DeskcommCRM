#!/usr/bin/env bash
# DeskcommCRM — gera os dois arquivos de ambiente do deploy pelo Dokploy.
#
#   DOMAIN=crm.exemplo.com.br OWNER_EMAIL=voce@exemplo.com.br \
#     bash deploy/dokploy/gerar-env.sh <pasta-de-saida>
#
# Escreve, com permissão 600 e sem imprimir nenhum valor:
#   <pasta>/supabase.env  → cole no Environment do serviço Compose do Supabase
#   <pasta>/crm.env       → cole no Environment do serviço Compose do CRM
#
# Roda uma vez, na instalação. Os segredos daqui não se regeneram depois: trocar
# POSTGRES_PASSWORD ou JWT_SECRET com o banco já criado quebra a instalação, e
# trocar CPF_ENCRYPTION_KEY ou NUVEMSHOP_OAUTH_ENCRYPTION_KEY torna ilegível o que
# já foi cifrado. Guarde os dois arquivos num cofre (Keychain, gerenciador de
# senhas) e apague a pasta.
#
# Mesmos geradores do kit: hex de 32 bytes e base64 de 32 bytes como o
# hostgator-setup-kit/install.sh; ANON_KEY e SERVICE_ROLE_KEY como o
# utils/generate-keys.sh do Supabase (HS256, 5 anos); VAPID como gerar_par_vapid.
set -euo pipefail

saida="${1:?uso: DOMAIN=... OWNER_EMAIL=... bash gerar-env.sh <pasta-de-saida>}"
: "${DOMAIN:?defina DOMAIN (ex.: crm.exemplo.com.br)}"
: "${OWNER_EMAIL:?defina OWNER_EMAIL (o e-mail do primeiro admin)}"
DESKCOMM_VERSION="${DESKCOMM_VERSION:-1.144.0}"
command -v openssl >/dev/null || { echo "openssl não encontrado" >&2; exit 1; }

umask 077
mkdir -p "$saida"
[ ! -e "$saida/supabase.env" ] && [ ! -e "$saida/crm.env" ] \
  || { echo "⛔ $saida já tem supabase.env ou crm.env: não sobrescrevo segredo." >&2; exit 1; }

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
read -r vapid_pub vapid_priv < <(vapid)
[ "${#vapid_pub}" -eq 87 ] && [ "${#vapid_priv}" -eq 43 ] || { echo "⛔ par VAPID inválido" >&2; exit 1; }
waha_key="$(hex)"
srh_token="$(hex)"
owner_password="$(hex 16)"

cat > "$saida/supabase.env" <<EOF
DOMAIN=$DOMAIN
TRAEFIK_NETWORK=dokploy-network
POSTGRES_PASSWORD=$pg_password
JWT_SECRET=$jwt_secret
ANON_KEY=$anon
SERVICE_ROLE_KEY=$service
SECRET_KEY_BASE=$(b64 48)
REALTIME_DB_ENC_KEY=$(hex 8)
PG_META_CRYPTO_KEY=$(b64 24)
S3_PROTOCOL_ACCESS_KEY_ID=$(hex 16)
S3_PROTOCOL_ACCESS_KEY_SECRET=$(hex 32)
DASHBOARD_USERNAME=supabase
DASHBOARD_PASSWORD=$(hex 16)
DISABLE_SIGNUP=true
SMTP_ADMIN_EMAIL=
SMTP_HOST=
SMTP_PORT=587
SMTP_USER=
SMTP_PASS=
SMTP_SENDER_NAME=DeskcommCRM
EOF

cat > "$saida/crm.env" <<EOF
DESKCOMM_VERSION=$DESKCOMM_VERSION
DOMAIN=$DOMAIN
TRAEFIK_NETWORK=dokploy-network
TRAEFIK_ROTA=deskcomm
REVERSE_PROXY=traefik
ACME_EMAIL=
NEXT_PUBLIC_APP_URL=https://$DOMAIN
NEXT_PUBLIC_ADMIN_URL=https://$DOMAIN
NEXT_PUBLIC_SUPABASE_URL=https://$DOMAIN
NEXT_PUBLIC_SUPABASE_ANON_KEY=$anon
SUPABASE_SERVICE_ROLE_KEY=$service
SUPABASE_INTERNAL_URL=http://supabase-envoy:8000
SUPABASE_SERVER_URL=http://supabase-envoy:8000
SUPABASE_DB_URL=postgresql://postgres:$pg_password@supabase-db:5432/postgres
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
WAHA_API_BASE_URL=http://waha:3000
WAHA_WEBHOOK_BASE_URL=http://app:3000
WHATSAPP_RESTART_ALL_SESSIONS=True
WAHA_API_KEY=$waha_key
WAHA_API_KEY_SHA512=$(printf '%s' "$waha_key" | openssl dgst -sha512 -hex | awk '{print $NF}')
WAHA_HMAC_SECRET=$(hex)
SRH_TOKEN=$srh_token
UPSTASH_REDIS_REST_URL=http://srh:80
UPSTASH_REDIS_REST_TOKEN=$srh_token
VAPID_PUBLIC_KEY=$vapid_pub
VAPID_PRIVATE_KEY=$vapid_priv
OWNER_EMAIL=$OWNER_EMAIL
OWNER_PASSWORD=$owner_password
AI_PROVIDER=
ANTHROPIC_API_KEY=
OPENROUTER_API_KEY=
OPENAI_API_KEY=
EOF

chmod 600 "$saida/supabase.env" "$saida/crm.env"
echo "✓ gerados $saida/supabase.env e $saida/crm.env (permissão 600; nenhum valor impresso)."
echo "  A senha inicial do admin está em OWNER_PASSWORD do crm.env. Depois do primeiro login:"
echo "  troque a senha no CRM e apague OWNER_PASSWORD do Environment do Dokploy."
