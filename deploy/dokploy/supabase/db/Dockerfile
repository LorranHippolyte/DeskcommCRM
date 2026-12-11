# Postgres do Supabase self-hosted (ref self-hosted/v0.8.1, a mesma que o
# hostgator-setup-kit fixa em SUPABASE_REF) com os scripts de init embutidos.
#
# Por que embutir: o Dokploy apaga e reclona a pasta do repositório a cada
# deploy, e bind mount de arquivo do repositório fica vazio ou aponta para o
# inode antigo (doc do Dokploy, "Volumes in Docker Compose Not Working"). Os
# arquivos de init vêm de docker/volumes/db/ da ref. O CRM não lê
# app.settings.jwt_secret nem app.settings.jwt_exp, por isso jwt.sql fica fora
# e esses valores não são gravados como configurações do banco.
FROM supabase/postgres:17.6.1.136@sha256:f371b5f3f2ac0a05703f33d6e6134515fb2498cab708fb948a0aeb7481467c00

COPY realtime.sql  /docker-entrypoint-initdb.d/migrations/99-realtime.sql
COPY webhooks.sql  /docker-entrypoint-initdb.d/init-scripts/98-webhooks.sql
COPY roles.sql     /docker-entrypoint-initdb.d/init-scripts/99-roles.sql
COPY _supabase.sql /docker-entrypoint-initdb.d/migrations/97-_supabase.sql
COPY logs.sql      /docker-entrypoint-initdb.d/migrations/99-logs.sql
COPY pooler.sql    /docker-entrypoint-initdb.d/migrations/99-pooler.sql
