#!/usr/bin/env bash
# Resolve o manifesto publicado de cada imagem. Rode no Mac antes de trocar a
# versão no Dokploy; o deploy recebe a tag e o digest juntos.
set -euo pipefail
versao="${1:?uso: bash resolver-digests.sh <versão>}"
[[ "$versao" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  printf '⛔ use uma versão no formato X.Y.Z.\n' >&2
  exit 1
}

digest() {
  local valor
  valor="$(docker buildx imagetools inspect "ghcr.io/melgarafael/$1:$versao" \
    --format '{{json .Manifest}}' | jq -er '.digest')" || return 1
  [[ "$valor" =~ ^sha256:[0-9a-f]{64}$ ]] || {
    printf '⛔ manifesto de %s sem digest SHA-256 válido.\n' "$1" >&2
    return 1
  }
  printf '%s\n' "$valor"
}

app="$(digest deskcommcrm)"
worker="$(digest deskcomm-worker)"
scheduler="$(digest deskcomm-scheduler)"
printf 'DESKCOMM_APP_DIGEST=%s\nDESKCOMM_WORKER_DIGEST=%s\nDESKCOMM_SCHEDULER_DIGEST=%s\n' "$app" "$worker" "$scheduler"
