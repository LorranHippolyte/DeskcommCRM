# DeskcommCRM no Dokploy

São três serviços **Compose** na VPS amd64, com configuração embutida nas imagens
e dados em volumes nomeados. O Dokploy pode apagar e reclonar o repositório a cada
deploy. A configuração depende do código desse checkout só na construção da imagem.

| Ordem | Serviço | Compose Path | Environment |
|---|---|---|---|
| 1 | `genesis-waha` | `./deploy/dokploy/waha/docker-compose.yml` | `waha.env` |
| 2 | `deskcomm-supabase` | `./deploy/dokploy/supabase/docker-compose.yml` | `supabase.env` |
| 3 | `deskcomm-crm` | `./docker-compose.prod.yml` | `crm.env` |

## Preparar no Mac

1. Aponte os subdomínios do CRM e do WAHA para a VPS. Se usar Cloudflare, comece
   em *DNS only* até o Traefik emitir os certificados.
2. Gere uma identidade de backup com `age-keygen -o <arquivo-temporário-protegido>`
   sob `umask 077`. Guarde a linha privada com `lh-secret set lh/age/<instância>`
   no Keychain do Mac e remova o arquivo temporário após conferir o cadastro.
   Obtenha o destinatário público com `age-keygen -y <arquivo-da-identidade>`
   antes de removê-lo. Só o destinatário público, com prefixo `age1`, vai no
   `BACKUP_AGE_RECIPIENT` dos serviços de WAHA e Supabase.
3. Defina `DOMAIN`, `WAHA_DOMAIN`, `OWNER_EMAIL` e `BACKUP_AGE_RECIPIENT` no
   ambiente do Mac e rode `bash deploy/dokploy/gerar-env.sh <pasta-de-saída>`. O
   script usa Bash 3.2+, OpenSSL e `htpasswd` com bcrypt. Escolha uma pasta fora
   de qualquer working tree Git e guarde os três arquivos no cofre. Complete
   SMTP no Supabase para convites e recuperação de senha. Configure o provedor
   de IA no CRM quando for usar.
4. Para outro par Supabase/CRM, defina o mesmo `DESKCOMM_INSTANCIA` nos respectivos
   serviços, com nome de projeto e domínio próprios. Isso separa rede privada,
   routers e volumes. O WAHA da operação tem rede, domínio, banco e nome fixos.
   Seu webhook global tem um único destino, configurado pelo
   `DESKCOMM_INSTANCIA` do WAHA. Um segundo CRM que precise receber eventos
   requer outro destino configurado no WAHA ou uma instância WAHA isolada, com os nomes exclusivos descritos no [runbook de restauração](restaurar.md#ensaio-periódico).

## Configurar e implantar

Confira **Docker Compose ≥ 2.24.4** em **Server → Monitoring** ou na tela
equivalente de informações do servidor no Dokploy. O override do CRM usa
`!reset` e depende desse piso.

Nos três serviços, selecione **Provider → GitHub** e a conexão GitHub App do
Dokploy já ligada à conta. Escolha o repositório do fork e a branch de deploy.
Para fork privado, confira **GitHub → Settings → Applications → app do Dokploy
→ Repository access** e autorize o repositório nessa instalação do app.

Use **Compose Type → Docker Compose** e deixe **Isolated Deployment** e
**Randomize** desligados. Deixe **Domains** vazia nos três serviços. Os routers
vêm das labels, usam `TRAEFIK_NETWORK` (por padrão `dokploy-network`) e devem
ter nomes únicos nessa rede. Deixe **Auto Deploy** desligado e faça a implantação
pelo botão **Deploy**, após conferir o backup nas atualizações. Use o GitHub App
para o checkout e o botão para implantar. Token, webhook de deploy e API ficam
fora do fluxo. As imagens do GHCR são públicas e dispensam registro privado
e token. [Configuração de Compose no Dokploy](https://docs.dokploy.com/docs/core/docker-compose)

Nos três serviços, cole o arquivo correspondente em **Environment**, ligue
**Create .env File** e cole a linha correspondente em **Advanced → Command**.
Troque `<app-name>` pelo **App Name** interno de cada serviço. O Dokploy executa
o comando a partir da raiz do checkout. Sem `--project-directory`, o Compose
resolve os caminhos relativos a partir do diretório do primeiro `-f`.

O comando padrão do Dokploy 0.31.11 força a raiz do checkout como diretório
do projeto e quebra os contextos de build do Supabase e do WAHA.

**WAHA**

```text
compose -p <app-name> --env-file deploy/dokploy/waha/.env -f deploy/dokploy/waha/docker-compose.yml up -d --build --remove-orphans
```

**Supabase**

```text
compose -p <app-name> --env-file deploy/dokploy/supabase/.env -f deploy/dokploy/supabase/docker-compose.yml up -d --build --remove-orphans
```

**CRM**

```text
compose -p <app-name> --env-file .env -f docker-compose.prod.yml -f docker-compose.traefik.yml -f docker-compose.dokploy.yml up -d --remove-orphans
```

O `migrate` é reconstruído pela política `pull_policy: build`. Após **Stop**,
use **Deploy** para executar o comando com os três arquivos.

- No **WAHA**, espere o Postgres e o WAHA ficarem saudáveis. A API usa
  `X-Api-Key`. O valor em texto está só no `crm.env` e precisa ser guardado no
  cofre para os clientes autorizados. O WAHA recebe o hash com prefixo
  `sha512:`. Swagger (na raiz) e dashboard (`/dashboard`) exigem Basic Auth
  do Traefik e a autenticação nativa. Mantenha o mesmo usuário/senha nos dois
  painéis e atualize o bcrypt junto ao trocar a senha. Preserve as aspas simples
  da linha `WAHA_PAINEL_BASICAUTH` no Environment.
- No **Supabase**, espere banco, Auth, REST, Realtime, Storage e Envoy ficarem
  prontos. O gateway atende só `/auth/v1`, `/rest/v1`, `/realtime/v1` e
  `/storage/v1` no domínio do CRM. Confirme na VPS que o Traefik não aceita
  forwarded headers de clientes externos. Deixe `forwardedHeaders.insecure`
  desativado e restrinja `trustedIPs` aos proxies conhecidos, quando houver,
  para o Auth receber um IP confiável no `X-Forwarded-For`.
- No **CRM**, espere `✓ migrate concluído (…s)` e registre o tempo no log da
  implantação. App, worker e scheduler sobem depois. No primeiro deploy de uma
  instalação **já existente**, confira os nomes dos volumes antes de subir.
  Volumes antigos com prefixo do projeto precisam ter os dados transferidos
  para os novos nomes com os serviços parados. Preserve os volumes originais e
  as chaves existentes. A guarda de banco vazio ajuda a detectar volume trocado.

### Primeiro acesso

1. Entre com `OWNER_EMAIL` e `OWNER_PASSWORD`, troque a senha e ative o TOTP
   nas configurações da sua conta. Confirme o segundo fator em uma nova sessão.
2. Abra `/admin/sistema` e confirme que **Exigir assinatura nas entregas do
   canal** está ligada. Mantenha a opção sempre ligada. Quando há configuração
   salva em `public.platform_settings`, ela prevalece sobre
   `WAHA_WEBHOOK_REQUIRE_SIGNATURE=true` do Environment. O `migrate` bloqueia
   a subida se a opção estiver desligada. Para recuperar o acesso a
   `/admin/sistema` nessa situação, use temporariamente
   `WAHA_WEBHOOK_PERMITIR_SEM_ASSINATURA=1` no Environment do CRM e dê **Deploy**.
   Religue a opção, retire a exceção e dê **Deploy** de novo.

3. Apague `OWNER_PASSWORD` e `MIGRATE_INSTALACAO_NOVA` do Environment do CRM.
   Para remover também do contêiner já criado, redeploye na próxima janela com
   o CRM parado. O migrate respeita o histórico de admins, inclusive revogações.
4. Desconecte esse número da Evolution ou do sistema anterior. No CRM, abra
   **Configurações → Canais** e escolha conectar o WhatsApp por QR. No celular,
   abra **Aparelhos conectados** e leia o QR mostrado no CRM. Um número deve
   ficar conectado em um sistema por vez. Confirme uma mensagem de entrada,
   uma de saída e a recepção assinada no CRM.

## Atualizar o CRM

Limite a manutenção com o CRM parado e o WAHA ativo a **30 minutos**. O WAHA
tenta reenviar o webhook a cada 30 segundos, com 60 tentativas. Se a janela
prevista passar de 30 minutos, dê **Stop** também no WAHA antes da manutenção.
As mensagens ficam no celular. Retome o WAHA pelo **Deploy** após o CRM estar
pronto para receber eventos.

1. Resolva os três digests no Mac com
   `bash deploy/dokploy/resolver-digests.sh <versão>` e guarde a versão, digests
   e revisão de Git atuais. O baseline embutido vem da revisão do fork que o
   Dokploy clona. Atualize essa revisão junto com as imagens da release.
2. Faça o [backup de manutenção](#backup-e-alertas) com o CRM parado e
   confirme que a cópia chegou ao R2. Confira que app, worker, scheduler e
   vigia continuam parados. Retome o Supabase no comando normal antes do CRM.
3. Troque `DESKCOMM_VERSION` e os três `DESKCOMM_*_DIGEST` no Environment do CRM.
   Enquanto o `app` for construído aqui (bloco TEMPORÁRIO do
   `docker-compose.dokploy.yml`), a versão nova não chega a ele: volte o bloco
   para a imagem publicada, ou refaça a branch `release/…` sobre a tag nova.
   Clique **Deploy**, confira duração e resultado do migrate, saúde do app e
   login. Falha de RLS lista as tabelas e bloqueia a subida.
4. Para voltar, mantenha o CRM parado, restaure a cópia anterior e volte a
   revisão, versão e os três digests anteriores antes de implantar. Siga o
   [runbook de restauração](restaurar.md).

## Atualizar o Supabase

**Stop** no Supabase derruba o CRM. Para atualizar, faça backup antes, pare o
CRM e leia o diff entre a ref implantada e a nova `SUPABASE_REF` do kit. Atualize
as imagens com tag e digest e revise os arquivos embutidos de `db/` e
`api-gw/`. Os SQL de init do Postgres rodam só na primeira inicialização do
volume. Se a ref exigir passos em banco existente, embuta-os num serviço
Compose e ensaie o Deploy com a mesma versão e dados restaurados antes de
levar à VPS. Atualize `SUPABASE_REF_IMPLANTADA` no CRM só
depois que o Supabase novo estiver no ar.

Mantenha o profile `studio` desativado na operação normal.

Para liberar espaço, use a limpeza de imagens sem uso e de cache de build no
Dokploy (**Docker → Images/Build Cache** ou as opções equivalentes em
**Web Server → Space**). Preserve os volumes de dados e de restauração.
[Limpeza no painel do Dokploy](https://docs.dokploy.com/docs/core/docker-dashboard)

## Backup e alertas

Às 03h UTC, o serviço `backup` de cada Compose grava uma cópia cifrada com
`age` e mantém as sete últimas. No Supabase, o dump do banco e o tar do
Storage são feitos em sequência e vão para o mesmo diretório. A diferença
entre os dois momentos é aceita no backup diário. O WAHA inclui o banco de
configuração e os bancos de sessão. Para disparar uma cópia com os escritores
parados, dê **Stop** no CRM e no Compose que vai copiar. Em **Advanced → Command**,
use o **App Name** do Supabase ou do WAHA e a linha correspondente. Clique
**Deploy**.

```text
compose -p <app-name> --env-file deploy/dokploy/supabase/.env -f deploy/dokploy/supabase/docker-compose.yml --profile backup up --build --exit-code-from backup-agora backup-agora
compose -p <app-name> --env-file deploy/dokploy/waha/.env -f deploy/dokploy/waha/docker-compose.yml --profile backup up --build --exit-code-from backup-agora backup-agora
```

Confira `✓ backup cifrado completo` e o diretório `snapshot-…`. Volte o
**Command** ao normal e use **Deploy** quando a janela permitir reabrir os
escritores. Configure **Volume Backups** para enviar
`${DESKCOMM_INSTANCIA:-deskcomm}_backups` e `${WAHA_BACKUP_VOLUME:-waha_backups}`
ao R2 após o backup das 03h UTC. Confira o primeiro upload, configure
notificações no Dokploy e siga o [ensaio de restauração](restaurar.md#ensaio-periódico).

Cadastre um monitor externo em `https://<domínio-do-crm>/api/v1/health` e ative
as notificações de falha de deploy e backup no Dokploy. Confira também a idade
do último snapshot no R2 e os logs de `migrate`, `backup` e `drain-vigia`.

## Riscos aceitos

O papel `agent_worker` tem `BYPASSRLS`, DML em `public` e permissão para executar
as funções desse schema, conforme o upstream. A redução desses privilégios fica
para uma issue no upstream, com o mapeamento das tabelas e funções que o runtime
usa. [Desenho do upstream](../../docs/deploy-selfhost/README.md)
