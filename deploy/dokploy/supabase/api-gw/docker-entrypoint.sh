#!/bin/sh
set -e

echo "Gerando configuração do Envoy..."

# Substitui só as variáveis previstas, com os valores lidos do ambiente.
# O printf copia os valores literalmente, sem expô-los nos argumentos do awk.
umask 077
awk '{
    while (match($0, /\$\{(ANON_KEY(_ASYMMETRIC)?|SERVICE_ROLE_KEY(_ASYMMETRIC)?|SUPABASE_(PUBLISHABLE_KEY|SECRET_KEY|PUBLIC_URL))\}/)) {
        nome = substr($0, RSTART + 2, RLENGTH - 3)
        printf "%s%s", substr($0, 1, RSTART - 1), ENVIRON[nome]
        $0 = substr($0, RSTART + RLENGTH)
    }
    print
}' /etc/envoy/lds.template.yaml > /etc/envoy/lds.yaml

if [ -n "$SUPABASE_SECRET_KEY" ] && \
   [ -n "$SUPABASE_PUBLISHABLE_KEY" ] && \
   [ -n "$SERVICE_ROLE_KEY_ASYMMETRIC" ] && \
   [ -n "$ANON_KEY_ASYMMETRIC" ]; then
  echo "Tradução de chaves sb_ ativa no Envoy"
else
  echo "Envoy usando chaves JWT legadas"
fi

echo "Configuração do Envoy gerada"
echo "Iniciando Envoy..."

exec envoy -c /etc/envoy/envoy.yaml "$@"
