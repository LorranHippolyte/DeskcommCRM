# Restaurar pelo Dokploy

Separe a revisão do fork, as versões e digests, os Environments originais
(incluindo JWT e chaves de cifra) e os snapshots da mesma janela. O Supabase
usa `banco.dump.age` e `storage.tar.gz.age` do mesmo diretório. O WAHA usa
`bancos.nul.age` e os dumps numerados correspondentes.

Mantenha **Create .env File** ligado nos três serviços. Os comandos abaixo
partem da raiz do checkout e usam o **App Name** interno de cada serviço.
Se a janela prevista exceder 30 minutos, dê **Stop** no WAHA antes de parar
o CRM. As mensagens ficam no celular enquanto o WAHA estiver parado.

1. Dê **Stop** no CRM. Preserve os volumes antigos e prepare um destino com
   banco e Storage novos. Use outro `DESKCOMM_INSTANCIA`, domínio e **App Name**
   para recuperar o Supabase sem afetar a origem, com a **mesma ref** e os
   Environments originais (mesmo JWT, mesma `POSTGRES_PASSWORD`, mesmas chaves).
   - Dê **Deploy** no Supabase de destino: Auth, Storage e Realtime criam os
     próprios schemas.
   - Crie a estrutura do CRM só com o `migrate`, da **mesma versão** do
     snapshot: no serviço do CRM de destino, com `MIGRATE_INSTALACAO_NOVA=1` e
     sem `OWNER_PASSWORD`, use o comando abaixo em **Advanced → Command** e
     dê **Deploy**. O app, o worker e o scheduler continuam parados.

     ```text
     compose -p <app-name> --env-file .env -f docker-compose.prod.yml -f docker-compose.traefik.yml -f docker-compose.dokploy.yml up --exit-code-from migrate migrate
     ```

   - O job valida e extrai o Storage antes de carregar os **dados** de
     `public`, `private`, `auth` e `storage` em uma transação. A estrutura é
     a do destino. O schema `realtime` (broadcast efêmero) fica de fora.
   - No WAHA, dê **Stop** antes da troca para evitar duas conexões com o mesmo
     número. Use um novo `WAHA_DB_VOLUME` e mantenha o serviço `waha` parado
     durante a carga.
2. Para recuperar do R2, use **Volume Backups → Restore**, selecione a cópia
   e informe o nome de um volume **novo**, que ainda não existe e não tem
   nenhum consumidor. Use, por exemplo, `<instância-destino>_restauro` para
   Supabase e `waha_restauro` para WAHA. Após o Dokploy restaurar a cópia,
   informe esse mesmo nome em `RESTAURAR_VOLUME` no **Environment** do Compose
   de destino. Só o job `restaurar` monta esse volume, em modo somente leitura.
   Para ler do volume local de backups do projeto de destino, deixe
   `RESTAURAR_VOLUME` ausente. [Restauração de volumes no Dokploy](https://docs.dokploy.com/docs/core/volume-backups)
3. No **Environment** do Compose a restaurar, preencha
   `RESTAURAR_SNAPSHOT=snapshot-…` e `RESTAURAR_AGE_IDENTITY` com a única linha
   privada `AGE-SECRET-KEY-…` guardada no Keychain. A chave privada fica no
   Environment somente durante a carga. Apague-a logo após a execução.
4. Em **Advanced → Command**, use o **App Name** interno daquele serviço e
   cole somente a linha correspondente. Clique **Deploy** e acompanhe o log.

   **Supabase**

   ```text
   compose -p <app-name> --env-file deploy/dokploy/supabase/.env -f deploy/dokploy/supabase/docker-compose.yml --profile restaurar up --build --exit-code-from restaurar restaurar
   ```

   **WAHA**

   ```text
   compose -p <app-name> --env-file deploy/dokploy/waha/.env -f deploy/dokploy/waha/docker-compose.yml --profile restaurar up --build --exit-code-from restaurar restaurar
   ```

   O job sobe apenas o banco necessário e termina. No Supabase, compare o
   número de tabelas de `public`, usuários de `auth.users` e linhas de
   `storage.objects` com a origem. No WAHA, compare os bancos e as contagens
   por índice com o catálogo e a origem. Se houver divergência ou falha,
   mantenha os consumidores parados e retome a partir de volumes novos.
5. Apague `RESTAURAR_AGE_IDENTITY`, `RESTAURAR_SNAPSHOT` e `RESTAURAR_VOLUME`
   do **Environment**. Remova também o job encerrado que recebeu essas
   variáveis. Dê **Deploy** com a linha correspondente do passo 4 até
   `--profile restaurar`, terminando em `rm -f restaurar`. Volte o **Command**
   ao normal.
6. Dê **Deploy** normal no Supabase e depois no CRM. O `migrate` reaplica
   o baseline idempotente. Confira o log do migrate, o login e a abertura
   de um anexo no domínio temporário. Para assumir a operação, siga o corte
   abaixo.

## Promover o destino e voltar à origem

1. Guarde os Environments anteriores e mantenha o CRM de origem parado. Dê
   **Stop** no Supabase de origem para liberar a rota de produção das APIs.
   No Supabase e no CRM de destino, troque `DOMAIN` pelo domínio de produção
   do CRM. Preserve o `DESKCOMM_INSTANCIA` próprio do destino. Dê **Deploy**
   no Supabase e depois no CRM. Confirme login e abertura de um anexo no
   domínio de produção.
2. No WAHA que vai operar, troque `DESKCOMM_INSTANCIA` pelo valor do destino
   e dê **Deploy** para atualizar o webhook global. Se também restaurou o
   WAHA, mantenha o WAHA anterior parado e use o `WAHA_DB_VOLUME` recuperado.
   Confirme o painel, a API e uma entrega assinada no CRM de destino.
3. Para voltar à origem, dê **Stop** no CRM e no Supabase de destino para
   liberar o domínio. Reimplante o Supabase e o CRM de origem com seus
   Environments, revisão, versão e digests anteriores. No WAHA, volte o
   `DESKCOMM_INSTANCIA` para o da origem. Se trocou o banco do WAHA, volte
   também ao volume anterior com ambos os WAHA parados. Dê **Deploy** no
   WAHA e confirme uma entrega assinada na origem. O banco de origem volta
   ao estado preservado antes da troca. Registre as mudanças recebidas pelo
   destino após o corte para reconciliá-las.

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
| 11/12/2026 (rodada 4) | Docker local, com os comandos exatos do runbook a partir da raiz do checkout | Snapshot gerado pelo `backup-agora`, copiado para um volume de transporte novo (simulando o Restore do R2) e restaurado com `RESTAURAR_VOLUME`: login 200, contagens e hash da `cpf_key` iguais à origem. Snapshot corrompido (dump cortado ao meio) barrado na conferência, com o destino intacto. |
