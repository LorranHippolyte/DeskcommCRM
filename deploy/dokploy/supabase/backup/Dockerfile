# Cliente Postgres 17 e ferramentas de backup, embutidos para o cron sobreviver
# a reclones e reinícios sem instalar pacotes na subida do contêiner.
FROM postgres:17.6-bookworm@sha256:f3bd19c606e442c3d7bdfa8002e03fe260a1023351e0ea4598032022b68dd6e3

ENV TZ=UTC
RUN apt-get update \
 && apt-get install -y --no-install-recommends age cron util-linux \
 && rm -rf /var/lib/apt/lists/*

COPY --chmod=0555 entrypoint.sh /usr/local/bin/backup-dokploy
COPY --chmod=0555 restaurar.sh /usr/local/bin/restaurar-dokploy
ENTRYPOINT ["/usr/local/bin/backup-dokploy"]
