# Restaurar pelo Dokploy

Separe a revisão do fork, as versões e digests, os Environments originais
(incluindo JWT e chaves de cifra) e os snapshots da mesma janela. O Supabase
usa `banco.dump.age` e `storage.tar.gz.age` do mesmo diretório. O WAHA usa
`bancos.nul.age` e os dumps numerados correspondentes.

1. Dê **Stop** no CRM. Preserve os volumes antigos e prepare um destino com
   banco e Storage novos. Use outro `DESKCOMM_INSTANCIA`, domínio e **App Name**
   para recuperar o Supabase sem afetar a origem, com a **mesma ref** e os
   Environments originais (mesmo JWT, mesma `POSTGRES_PASSWORD`, mesmas chaves).
   - Dê **Deploy** no Supabase de destino: Auth, Storage e Realtime criam os
     próprios schemas.
   - Crie a estrutura do CRM só com o `migrate`, da **mesma versão** do
     snapshot: no serviço do CRM de destino, com `MIGRATE_INSTALACAO_NOVA=1` e
     sem `OWNER_PASSWORD`, use em **Advanced → Command** o comando habitual
     até os três `-f`, terminando em `up --exit-code-from migrate migrate`, e
     dê **Deploy**. O app, o worker e o scheduler continuam parados.
   - A restauração do Supabase traz só os **dados** de `public`, `private`,
     `auth` e `storage`, numa transação. A estrutura é a do destino. O schema
     `realtime` (broadcast efêmero) fica de fora.
   - No WAHA, dê **Stop** antes da troca para evitar duas conexões com o mesmo
     número. Use um novo `WAHA_DB_VOLUME` e mantenha o serviço `waha` parado
     durante a carga.
2. Se recuperar do R2, use **Volume Backups → Restore** no volume de backups
   do destino. Se o volume ainda não aparecer no painel, faça um **Deploy**
   com o comando do passo 4, trocando `up --exit-code-from restaurar restaurar`
   por `up --no-start restaurar`, para criar o volume. Aponte para o volume de
   backups, nunca para o volume do banco nem do Storage.
3. No **Environment** do Compose a restaurar, preencha
   `RESTAURAR_SNAPSHOT=snapshot-…` e `RESTAURAR_AGE_IDENTITY` com a única linha
   privada `AGE-SECRET-KEY-…` guardada no Keychain. A chave privada fica no
   Environment somente durante a carga. Apague-a logo após a execução.
4. Em **Advanced → Command**, use o **App Name** interno daquele serviço e
   cole somente a linha correspondente. Clique **Deploy** e acompanhe o log.

   **Supabase**

   ```text
   compose -p <app-name> -f deploy/dokploy/supabase/docker-compose.yml --profile restaurar up --exit-code-from restaurar restaurar
   ```

   **WAHA**

   ```text
   compose -p <app-name> -f deploy/dokploy/waha/docker-compose.yml --profile restaurar up --exit-code-from restaurar restaurar
   ```

   O job sobe apenas o banco necessário e termina. No Supabase, compare o
   número de tabelas de `public`, usuários de `auth.users` e linhas de
   `storage.objects` com a origem. No WAHA, compare os bancos e as contagens
   por índice com o catálogo e a origem. Se houver divergência ou falha,
   mantenha os consumidores parados e retome a partir de volumes novos.
5. Apague `RESTAURAR_AGE_IDENTITY` e `RESTAURAR_SNAPSHOT` do **Environment**.
   Remova também o job encerrado que recebeu essas variáveis. Para isso,
   faça um **Deploy** com a mesma linha do passo 4 até `--profile restaurar`,
   terminando em `rm -f restaurar`. Volte o **Command** ao normal.
6. Dê **Deploy** normal no Supabase e depois no CRM. O `migrate` reaplica
   o baseline idempotente. Confira o log do migrate, o login e a abertura
   de um anexo. Se também restaurou o WAHA, dê **Deploy** normal nele só
   quando o WAHA anterior estiver parado e o destino estiver pronto para
   assumir as sessões. Confirme o painel, a API e uma entrega assinada no CRM.

**Exceção para banco existente.** O job recusa um destino que já tenha
usuários no Auth. `RESTAURAR_SOBRE_BANCO_EXISTENTE=1` libera essa trava: as
tabelas que o snapshot traz são esvaziadas e recarregadas. Use só numa cópia
descartável, com os volumes antigos preservados e um Storage vazio, e remova
a variável com as demais ao terminar.

## Ensaio periódico

Repita o fluxo num projeto descartável do Dokploy com `DESKCOMM_INSTANCIA`,
domínio e **App Names** próprios. Se incluir WAHA, use nomes exclusivos em
`WAHA_DB_VOLUME`, `WAHA_MEDIA_VOLUME`, `WAHA_BACKUP_VOLUME`, `WAHA_NETWORK`
e `WAHA_ROTA`. Declare `WAHA_NETWORK` também no CRM de ensaio. Mantenha
parado o serviço `waha` que recebeu sessões de produção. Valide o pareamento
e o webhook com um número de teste em um ambiente de ensaio próprio.

Registre data, IDs dos snapshots, tempo total, contagens e resultado no log
operacional de implantação da instância. Use o tempo medido para planejar a
próxima janela.

### Ensaios registrados

| Data | Onde | Resultado |
|---|---|---|
| 11/12/2026 | Docker local (ensaio, Supabase da ref v0.8.1, CRM 1.144.0) | Restauração do Supabase em cerca de 2 s (banco de ensaio pequeno). Contagens iguais à origem (usuários, organizações, admins, segredos, 50 modelos), hash da `cpf_key` idêntico, login com a senha antiga = 200 e `migrate` idempotente depois. WAHA restaurado num projeto descartável com volumes, rede e rota próprios: os mesmos bancos da origem (configuração e banco do engine NOWEB). |

