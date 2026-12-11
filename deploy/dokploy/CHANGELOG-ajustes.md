# Ajustes do deploy no Dokploy

## Parte A

- **A1** — Papel DML com BYPASSRLS, ACL do dono e auditoria só de inclusão. A inspeção das conexões do runtime não encontrou DDL direto. `docker/migrate/entrypoint.sh:252`, `deploy/dokploy/gerar-env.sh:129`, `docker-compose.dokploy.yml:68`.
- **A2** — Conninfo sem senha, SQL com `\getenv` e cabeçalhos em arquivo temporário. Health diretamente no Auth. `docker/migrate/entrypoint.sh:37`, `docker/migrate/entrypoint.sh:313`, `docker/migrate/entrypoint.sh:324`.
- **A3** — Conferência das chaves existentes antes do baseline e conferência transacional após a semeadura, com falha em divergência. `docker/migrate/entrypoint.sh:114`.
- **A4** — Bootstrap condicionado ao histórico, e-mail normalizado e mascarado, validação de controles e falha HTTP sem corpo. A promoção preserva revogações. `docker/migrate/entrypoint.sh:14`, `docker/migrate/entrypoint.sh:293`, `docker/migrate/dono.sql:8`.
- **A5** — Aviso quando sobram apenas módulos suspensos, cauda do log nas falhas e diagnóstico de leitura de tabelas. `docker/migrate/entrypoint.sh:156`, `docker/migrate/entrypoint.sh:199`.
- **A6** — Public vazio exige autorização explícita de instalação nova. `docker/migrate/entrypoint.sh:103`.
- **A7** — Conferência da ref declarada contra a ref do kit. `docker/migrate/entrypoint.sh:34`.
- **A8** — Lista tabelas sem RLS com privilégios de API, inclusive por coluna, e bloqueia a subida. `docker/migrate/entrypoint.sh:232`.
- **A9** — Postgres Bookworm 17.6 pinado na imagem do migrate. `docker/migrate/Dockerfile:19`.
- **A10** — Vigia usa imagem do scheduler, valida hexadecimal e roda curl com header em arquivo 600 a cada 15 minutos. `docker-compose.dokploy.yml:141`.
- **A11** — Aliases para Supabase, Redis e SRH. As URLs internas e o Envoy usam esses nomes, com preservação do alias do tenant Realtime. `deploy/dokploy/supabase/docker-compose.yml:102`, `deploy/dokploy/supabase/api-gw/cds.yaml:18`, `docker-compose.dokploy.yml:132`.
- **A12** — Quatro prefixos no Traefik. Envoy sem rotas de administração, meta e Studio no profile com porta de loopback. `deploy/dokploy/supabase/docker-compose.yml:47`, `deploy/dokploy/supabase/docker-compose.yml:130`, `deploy/dokploy/supabase/api-gw/Dockerfile:4`.
- **A13** — Header de rate limit configurável e verificação de encaminhamento no Traefik descrita no runbook. `deploy/dokploy/supabase/docker-compose.yml:152`, `deploy/dokploy/README.md:63`.
- **A14** — Rotação json-file no Supabase, migrate e vigia. `deploy/dokploy/supabase/docker-compose.yml:31`, `docker-compose.dokploy.yml:33`.
- **A15** — Tetos de memória dos serviços Supabase. `deploy/dokploy/supabase/docker-compose.yml:46`, `deploy/dokploy/supabase/docker-compose.yml:358`.
- **A16** — Nomes determinísticos de volumes e rede privada e prefixo dos routers por instância. `deploy/dokploy/supabase/docker-compose.yml:421`, `deploy/dokploy/supabase/docker-compose.yml:436`, `docker-compose.dokploy.yml:196`.
- **A17** — HMAC exigido no CRM e configurado no webhook global do WAHA. Bloqueio público do prefixo inteiro. `deploy/dokploy/gerar-env.sh:149`, `deploy/dokploy/waha/docker-compose.yml:49`, `docker-compose.dokploy.yml:85`.
- **A18** — Backup diário cifrado com age, dump e tar do Storage, sete snapshots e procedimento de recuperação. `deploy/dokploy/supabase/docker-compose.yml:396`, `deploy/dokploy/supabase/backup/entrypoint.sh:39`, `deploy/dokploy/restaurar.md:34`.
- **A19** — Configuração do Dokploy, ordem, janela de atualização/rollback, Studio, TOTP e alertas. `deploy/dokploy/README.md:35`, `deploy/dokploy/README.md:95`, `deploy/dokploy/README.md:132`, `deploy/dokploy/supabase/docker-compose.yml:27`.
- **A20** — Ambientes 600 gerados em Bash 3.2, digests da 1.144.0 e resolução das três imagens para versões futuras. `deploy/dokploy/gerar-env.sh:109`, `deploy/dokploy/gerar-env.sh:183`, `deploy/dokploy/resolver-digests.sh:13`.

## Parte B

- **B1** — WAHA NOWEB independente e PG privado, API por chave e painel por Basic Auth mais autenticação nativa. O backup inclui a configuração e todos os bancos de sessão. `deploy/dokploy/waha/docker-compose.yml:18`, `deploy/dokploy/waha/docker-compose.yml:23`, `deploy/dokploy/supabase/backup/entrypoint.sh:47`.
- **B2** — WAHA embutido desativado, dependência removida com `!reset`, CRM na rede WAHA por alias dedicado. `docker-compose.dokploy.yml:63`, `docker-compose.dokploy.yml:81`, `docker-compose.dokploy.yml:121`.
- **B3** — Chave em texto no CRM, hash no WAHA, HMAC idêntico e bcrypt do painel. O mesmo par nos dois controles permite a passagem do único header Authorization. `deploy/dokploy/gerar-env.sh:78`, `deploy/dokploy/gerar-env.sh:171`.
- **B4** — Corte da Evolution, sequência WAHA → Supabase → CRM e QR no CRM. `deploy/dokploy/README.md:9`, `deploy/dokploy/README.md:89`.
- **B5** — O CRM lê e preserva a configuração da sessão quando atualiza o filtro. Os webhooks por sessão de outras ferramentas são preservados e o MCP por polling segue independente. `lib/waha/client.ts:613`, `deploy/dokploy/waha/docker-compose.yml:47`.
- **B6** — `bash -n` com Bash 3.2 e `shellcheck -S warning` limpos nos cinco scripts do deploy. O shell inline do vigia também foi conferido. `docker-compose.dokploy.yml:159`.

## Verificação e pendências

Compose validado estaticamente com os três modelos e o profile Studio. LDS,
CDS e bootstrap do Envoy passaram no parser YAML. Os arquivos do upstream
ficaram intactos. A entrega é de infraestrutura do fork privado.

Pendente por escopo de validação sem containers: build e pull dos pins,
execução do migrate com Postgres e Auth, teste de RLS, roteamento na VPS,
pareamento e recebimento HMAC, upload ao R2 e ensaio de restauração. O
`resolver-digests.sh` teve validação estática, sem consulta aos manifests.

## Rodada 2

- **R1** — Supabase e WAHA ganharam o serviço de execução única `restaurar`,
  acionado pelo profile homônimo no Dokploy. A carga usa a chave age em
  tmpfs, valida os arquivos e o destino, restaura em fluxo e registra as
  contagens no log. Novos dumps preservam ACLs. Na recuperação de snapshots
  antigos, o Supabase inicializado fornece as permissões da plataforma.
  O runbook cobre R2, limpeza das credenciais, carga antes do migrate e
  ensaio isolado. O backup manual também passou a um serviço do Compose,
  `backup-agora`.
- **R2** — Os três serviços usam o Provider GitHub, com acesso do GitHub App
  ao fork e branch de deploy. Auto Deploy fica desligado e o botão **Deploy**
  é acionado após a conferência do backup nas atualizações. O GHCR é público.
- **R3** — O primeiro acesso inclui a conferência da assinatura em
  `/admin/sistema`. O migrate emite `⚠` na divergência entre
  `WAHA_WEBHOOK_REQUIRE_SIGNATURE=true` e a linha salva com a exigência
  desligada, sem alterar dados nem impedir a subida.
- **R4** — A rede interna e a rede WAHA anunciam o mesmo alias de app por
  instância. O vigia usa esse alias no cron, e o GoTrue conserva o alias da
  rede privada que usa para os modelos de e-mail.

Validação local com Bash 3.2, ShellCheck e configuração estática dos três
Composes. Exercitados os fluxos de restore com age e dublês de Postgres/tar,
além do aviso do migrate e do comando gerado pelo vigia para instância própria.
O ensaio com bancos e volumes reais, o R2 e a implantação no Dokploy ficam
pendentes de uma janela com containers.

## Rodada 3 (orquestrador, depois do ensaio em containers reais)

- **Restauração do Supabase refeita** (`supabase/backup/restaurar.sh`): a carga com `--clean` da estrutura inteira quebrava nas partições de `realtime.messages` e no `DROP SCHEMA realtime`. Agora segue o método do kit: a estrutura vem do destino (Supabase da mesma ref + `migrate` do CRM com `MIGRATE_INSTALACAO_NOVA=1`), e o job carrega só os dados de `public`, `private`, `auth` e `storage`, numa transação, com `session_replication_role = replica` e `TRUNCATE` nominal das tabelas do snapshot. Trava: destino com usuário no Auth.
- **Storage novo aceito**: a trava olha arquivos, não pastas (o Storage cria `stub/` vazio ao subir).
- **`pg_restore -f -`** na preparação de permissões (o PG 17 exige `-f` ou `-d`); essa etapa saiu com a reescrita.
- **`restaurar.md`**: ordem nova do passo 1 e registro dos ensaios de 11/12/2026.

## Rodada 4

- **R4.1** — O Supabase valida e extrai o Storage antes da carga de dados. No
  Supabase e no WAHA, `psql` só recebe `COMMIT` após `age` e `pg_restore`
  terminarem com sucesso. Uma falha encerra a sessão sem confirmar a carga
  daquele banco. Efeitos de `setval` podem permanecer no destino descartável.
- **R4.2** — Removidos `jwt.sql`, as variáveis JWT do `db` e os parâmetros
  `PGRST_APP_SETTINGS_JWT_*`. O CRM dispensa `app.settings.jwt_secret`.
- **R4.3** — Os três serviços usam **Create .env File** e um **Command**
  explícito, com cada `.env` e os caminhos resolvidos a partir do checkout.
  O diretório do primeiro `-f` determina os caminhos relativos do Compose.
- **R4.4** — A cópia do R2 entra num volume novo indicado por `RESTAURAR_VOLUME`
  e montado somente para leitura pelo job. Sem a variável, o job lê o backup
  local. O runbook cobre o corte e a volta de domínio e webhook.
- **R4.5** — O `migrate` bloqueia a subida se o ambiente exigir assinatura e
  `platform_settings` a desativar. A exceção temporária
  `WAHA_WEBHOOK_PERMITIR_SEM_ASSINATURA=1` emite aviso e preserva o dado.
- **R4.6** — O WAHA reenvia a cada 30 segundos por até 60 tentativas. Janelas
  superiores a 30 minutos começam com **Stop** também no WAHA.
- **R4.7** — `gerar-env.sh` recusa destinos numa working tree Git. Os arquivos
  de ambiente do Dokploy entram nas exclusões do Git e do build.
- **R4.8** — O Envoy renderiza os valores pelo ambiente e registra o caminho
  sem query nem `Referer`. O formatter foi conferido na [documentação do Envoy v1.39.1](https://www.envoyproxy.io/docs/envoy/v1.39.1/api-v3/extensions/formatter/req_without_query/v3/req_without_query.proto).
- **R4.9** — Mantido `GOTRUE_RATE_LIMIT_HEADER`. No GoTrue v2.196.0, a linha
  `if valuesStr == "" {` de `performRateLimitingWithHeader` leva ao aviso e ao
  retorno antecipado sem aplicar o limite por header. O Envoy preserva a
  ausência de `X-Forwarded-For` na chamada interna com `skip_xff_append: true`.
  A action do CRM mantém o limite por IP do navegador.
  [Código do GoTrue v2.196.0](https://github.com/supabase/auth/blob/v2.196.0/internal/api/middleware.go#:~:text=valuesStr%20%3A%3D%20req.Header.Get%28limitHeader%29)
- **R4.10** — Os privilégios do `agent_worker` seguem o upstream. A redução
  de escopo ficou registrada em **Riscos aceitos** para uma issue no upstream.
- **R4.11** — O guia exige Compose ≥ 2.24.4, aponta a limpeza de imagens e
  cache pelo Dokploy e registra que o banco e o Storage são copiados em sequência.
- **R4.12** — Conferência dos Markdown do deploy concluída e linhas vazias
  finais removidas. Bash 3.2, ShellCheck, `git diff --check` e `config -q` dos
  três modelos aprovados. Dublês exercitaram as falhas de `age`, `pg_restore`
  e Storage, além do bloqueio e da exceção do `migrate`.

### Ensaio da rodada 4 (orquestrador, containers reais, 11/12/2026)

Do zero, com os comandos do runbook a partir da raiz (sem `--project-directory`): WAHA, Supabase e CRM saudáveis; migrate verde; GUC `app.settings.jwt_secret` ausente; login 200, senha errada 400, signup 422, `/pg/` e `/` 403; log do Envoy sem query e sem `Referer`; migrate barra a subida com `exigir_assinatura_no_webhook=false`; backup pelo `backup-agora`; restauração pelo volume de transporte com login 200 e contagens iguais; snapshot corrompido barrado sem tocar no destino.

