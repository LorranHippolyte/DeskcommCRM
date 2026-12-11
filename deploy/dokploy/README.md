# DeskcommCRM no Dokploy

Como rodar o DeskcommCRM numa VPS gerida pelo [Dokploy](https://dokploy.com), com o
Supabase self-hosted na mesma máquina e **nada fora do Dokploy**: sem script no host,
sem cron do sistema, sem `docker run` avulso. Tudo o que o `hostgator-setup-kit` faz
no host (banco, chaves, admin, vigia do dreno) vira serviço de compose.

O kit continua sendo o caminho de quem instala numa VPS limpa. Este diretório é para
quem já opera a VPS pelo Dokploy (ou Coolify, com as mesmas ideias).

## O que sobe

Dois serviços **Compose** no mesmo projeto do Dokploy, apontando para este repositório:

| Serviço no Dokploy | Compose Path | O que tem |
|---|---|---|
| `deskcomm-supabase` | `deploy/dokploy/supabase/docker-compose.yml` | db, auth, rest, realtime, storage, imgproxy, meta, gateway Envoy (Studio desligado) |
| `deskcomm-crm` | `docker-compose.prod.yml` (+ os overrides no comando) | migrate, app, worker, scheduler, waha, redis, srh, drain-vigia |

Os dois se falam pela rede `deskcomm_private`, criada pelo Supabase. Só o `app` e o
gateway do Supabase entram na rede do Traefik (`dokploy-network`), no **mesmo domínio**:
o Supabase atende `/auth/v1`, `/rest/v1`, `/realtime/v1`, `/storage/v1`,
`/functions/v1` e `/graphql/v1` (prioridade 500), o app atende o resto. O banco não
tem porta publicada.

## Por que as coisas são assim

- **Nada montado da pasta do repositório.** O Dokploy apaga e reclona essa pasta a
  cada deploy, e um bind mount de `./arquivo` fica vazio ou aponta para o arquivo
  antigo. Configuração vai embutida em imagem pequena (`docker/migrate/`,
  `supabase/db/`, `supabase/api-gw/`); dados vão em volume nomeado (`db-data`,
  `storage-data`, `waha-data`), que também aparecem no *Volume Backups* do Dokploy.
- **Versão fixa.** `DESKCOMM_VERSION` (ex.: `1.144.0`) escolhe as três imagens do
  GHCR. Nada de `:stable` com `pull_policy: always`. Atualizar é trocar o número e
  redeployar.
- **A VPS não compila o CRM.** Worker e scheduler perdem o `build:` do compose do
  upstream; só o `migrate` (Debian + psql + o kit) e as duas imagens de config do
  Supabase são construídos, em segundos.
- **O banco é preparado a cada deploy** pelo serviço `migrate`
  (`docker/migrate/entrypoint.sh`), com as funções do próprio kit: extensões,
  baseline reaplicado em até três passadas, conferência das regras de RLS (falta
  regra = deploy para), chaves de cifra em `private.app_secrets` e o primeiro admin.
  App, worker e scheduler só sobem depois que ele termina com sucesso.
- **O vigia do dreno** (`drain-vigia`) substitui o `drain-watchdog.sh` que o kit põe
  no crontab do host: chama o dreno de eventos a cada 15 min, mesmo com o scheduler
  fora do ar.

## Instalação

### 1. Segredos

Numa máquina sua (não na VPS), com o domínio já decidido:

```bash
DOMAIN=crm.exemplo.com.br OWNER_EMAIL=voce@exemplo.com.br \
  bash deploy/dokploy/gerar-env.sh ~/deskcomm-segredos
```

Saem `supabase.env` e `crm.env`, com permissão 600, sem nada impresso na tela.
Guarde-os num cofre: `POSTGRES_PASSWORD`, `JWT_SECRET`, `CPF_ENCRYPTION_KEY` e
`NUVEMSHOP_OAUTH_ENCRYPTION_KEY` **não podem mudar** depois da instalação.

Preencha à mão, se for usar: SMTP do Auth (`supabase.env`, sem ele não sai e-mail de
convite nem de recuperação de senha) e o provedor de IA (`crm.env`).

### 2. DNS

Registro `A` do domínio para o IP da VPS. Com Cloudflare, comece em *DNS only*
(nuvem cinza) até o certificado do Let's Encrypt sair.

### 3. Supabase

1. No projeto do Dokploy: **Create Service → Compose**, nome `deskcomm-supabase`.
2. Provider: o repositório, branch de deploy, **Compose Path**
   `./deploy/dokploy/supabase/docker-compose.yml`.
3. **Environment**: cole o `supabase.env`.
4. Deploy. Espere todos os serviços *healthy*.

### 4. CRM

1. **Create Service → Compose**, nome `deskcomm-crm`, mesmo repositório e branch,
   **Compose Path** `./docker-compose.prod.yml`.
2. **Advanced → Command**, comando completo (substitui o padrão, que usa um arquivo
   só e `--build`):

   ```
   compose -p <app-name> -f docker-compose.prod.yml -f docker-compose.traefik.yml -f docker-compose.dokploy.yml up -d --remove-orphans
   ```

   `<app-name>` é o nome interno que o Dokploy mostra no comando padrão.
3. **Environment**: cole o `crm.env`.
4. **Não** cadastre domínio na aba *Domains*: as rotas já vêm nas labels do
   `docker-compose.traefik.yml`, com `TRAEFIK_ROTA=deskcomm`.
5. Deploy. No log, o `migrate` termina com `✓ migrate concluído`; depois o app fica
   *healthy*.

### 5. Primeiro acesso

1. Entre com `OWNER_EMAIL` e a `OWNER_PASSWORD` do `crm.env`.
2. Troque a senha no CRM.
3. **Apague `OWNER_PASSWORD`** do Environment do `deskcomm-crm`. Os próximos deploys
   pulam a criação do admin.
4. Conecte o WhatsApp pelo QR code (WAHA, sessão `default`).

## Atualizar

Troque `DESKCOMM_VERSION` no Environment do `deskcomm-crm` e redeploye. O `migrate`
reaplica o baseline da nova versão antes de o app novo subir. Durante esse minuto o
app antigo segue no ar; a disputa que isso pode gerar é o que as três passadas do
baseline curam. Em caso de falha, o log do `migrate` diz se foi disputa (redeploye
num horário calmo) ou erro de dado ou permissão (não insista: leia o erro).

O Supabase só muda quando o `SUPABASE_REF` do kit muda: troque as imagens em
`supabase/docker-compose.yml` e recopie os arquivos de `db/` e `api-gw/` da nova ref.

## Backup

Volumes `db-data` e `storage-data` do `deskcomm-supabase` e `waha-data` do
`deskcomm-crm`, pelo *Volume Backups* do Dokploy para um destino S3. Ensaie a
restauração antes de confiar nele.

## Studio do Supabase

Desligado. Para usar por um tempo: `COMPOSE_PROFILES=studio` no Environment do
`deskcomm-supabase` e redeploy. Ele não ganha rota pública; acesse por túnel SSH.
