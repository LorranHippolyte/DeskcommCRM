# Gateway Envoy do Supabase self-hosted (ref self-hosted/v0.8.1) com a
# configuração embutida, pelo mesmo motivo do db/Dockerfile: o Dokploy reclona
# a pasta do repositório a cada deploy. A base vem de docker/volumes/api/envoy/.
# As rotas /pg/, /api/mcp, /mcp e / do Studio foram retiradas de propósito:
# a administração fica no profile studio e só é acessível via loopback.
FROM envoyproxy/envoy:v1.39.1@sha256:57e14a549d7bd43c8d3f6d03e8cfa653e037d4b38e133acd9b54f38c524401b4

COPY envoy.yaml lds.template.yaml cds.yaml /etc/envoy/
COPY docker-entrypoint.sh /docker-entrypoint.sh
ENTRYPOINT ["/bin/sh", "/docker-entrypoint.sh"]
