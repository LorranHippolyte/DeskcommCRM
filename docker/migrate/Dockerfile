# DeskcommCRM — imagem do serviço `migrate` (deploy por Dokploy).
#
# Faz no banco o que o `install.sh` e o `update.sh` fazem quando rodam no host:
# extensões, baseline reaplicado em até três passadas, conferência das regras de
# isolamento, chaves de cifra e o primeiro admin. O código é o do próprio kit
# (`hostgator-setup-kit/_common.sh`), carregado pelo `entrypoint.sh`, para não
# divergir dele a cada release.
#
# POR QUE UMA IMAGEM, E NÃO O KIT MONTADO DO REPOSITÓRIO
# O Dokploy apaga e reclona a pasta do código a cada deploy. Um bind mount de
# `./hostgator-setup-kit` aponta para o inode antigo, e o contêiner pode ler a
# pasta vazia (documentação do Dokploy, "Volumes in Docker Compose Not Working").
# Copiado para a imagem, o kit e o baseline são os da versão do deploy. A
# imagem é pequena e o build leva segundos: o `next build` pesado continua fora
# da VPS (o app, o worker e o scheduler vêm prontos do GHCR).
#
# Base Debian, e não Alpine: o kit é bash, usa substituição de processo e
# `comm`/`sort` do coreutils, e a versão do psql acompanha a do servidor (17).
FROM postgres:17.6-bookworm@sha256:f3bd19c606e442c3d7bdfa8002e03fe260a1023351e0ea4598032022b68dd6e3

RUN apt-get update \
 && apt-get install -y --no-install-recommends curl ca-certificates jq python3 \
 && rm -rf /var/lib/apt/lists/*

COPY hostgator-setup-kit/ /kit/
# O kit chama `pg_container ... -v <baseline>:/b.sql:ro ... psql -f /b.sql`.
# Com o arquivo já em /b.sql, o `pg_container` do entrypoint só descarta as
# flags do docker e roda o psql daqui de dentro.
COPY supabase/baseline.sql /b.sql
COPY docker/migrate/entrypoint.sh /migrate/entrypoint.sh
COPY docker/migrate/dono.sql /migrate/dono.sql

RUN chmod 0555 /migrate/entrypoint.sh

USER postgres
WORKDIR /tmp
ENTRYPOINT ["/migrate/entrypoint.sh"]
