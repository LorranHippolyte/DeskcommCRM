# Gateway Envoy do Supabase self-hosted (ref self-hosted/v0.8.1) com a
# configuração embutida, pelo mesmo motivo do db/Dockerfile: o Dokploy reclona
# a pasta do repositório a cada deploy. Arquivos copiados sem alteração de
# docker/volumes/api/envoy/ da ref.
FROM envoyproxy/envoy:v1.39.1

COPY envoy.yaml lds.template.yaml cds.yaml /etc/envoy/
COPY docker-entrypoint.sh /docker-entrypoint.sh
ENTRYPOINT ["/bin/sh", "/docker-entrypoint.sh"]
