-- DeskcommCRM — promoção do primeiro admin (serviço `migrate`, deploy por Dokploy).
--
-- Porte do bloco "Criando o primeiro admin" do hostgator-setup-kit/install.sh.
-- A diferença é de forma, não de regra: lá os valores entram por interpolação do
-- shell num heredoc; aqui entram como variáveis do psql (`-v`), lidas por
-- `current_setting`, porque o psql não substitui `:var` dentro de `$$ ... $$`.
-- Assim um e-mail com aspas não vira SQL.
--
-- Uso: psql -v ON_ERROR_STOP=1 -v owner_email=... -v app_locale=pt-BR -v ai_provider=... -f dono.sql
-- O usuário já precisa existir em auth.users (o entrypoint o cria pela Admin API do GoTrue).

select set_config('deskcomm.owner_email', :'owner_email', false),
       set_config('deskcomm.app_locale', :'app_locale', false),
       set_config('deskcomm.ai_provider', :'ai_provider', false);

do $$
declare
  v_org uuid;
  v_uid uuid;
  v_email text := current_setting('deskcomm.owner_email');
  v_locale text := coalesce(nullif(current_setting('deskcomm.app_locale'), ''), 'pt-BR');
  v_provider text := current_setting('deskcomm.ai_provider');
begin
  select id into v_uid from auth.users where email = v_email;
  if v_uid is null then
    raise exception 'usuário % não encontrado no auth.users (a criação no Auth falhou?)', v_email;
  end if;

  select id into v_org from public.organizations where slug = 'minha-empresa';
  if v_org is null then
    insert into public.organizations (slug, display_name, legal_name, locale, created_by)
    values ('minha-empresa', 'Minha Empresa', 'Minha Empresa', v_locale, v_uid)
    returning id into v_org;
  else
    update public.organizations
       set locale = v_locale
     where id = v_org and coalesce(locale, 'pt-BR') = 'pt-BR';
  end if;

  -- Provedor de IA escolhido: mesma regra do install.sh (o trigger
  -- fn_seed_org_llm_defaults semeia 'anthropic'; o par provider + modelo vai inteiro).
  if v_provider not in ('', 'anthropic') then
    update public.organizations
       set settings = jsonb_set(coalesce(settings, '{}'::jsonb), '{llm,provider}', to_jsonb(v_provider), true)
     where id = v_org;
    update public.organizations o
       set settings = jsonb_set(o.settings, '{llm,default_model}', to_jsonb(c.model_id), true)
      from (select m.model_id from public.ai_models m
             where m.provider = v_provider and m.is_default_for_provider
               and m.supports_tools and m.deprecated_at is null
             limit 1) c
     where o.id = v_org
       and not exists (select 1 from public.ai_models a
                        where a.provider = v_provider
                          and a.model_id = o.settings->'llm'->>'default_model');
  end if;

  insert into public.user_organizations (user_id, organization_id, role, accepted_at)
  values (v_uid, v_org, 'admin', now())
  on conflict (user_id, organization_id) do update set role = 'admin', revoked_at = null;

  -- mfa_required explícito (false): o default da coluna é true e faria toda
  -- instalação nascer exigindo TOTP do dono (ver o comentário no install.sh).
  if not exists (select 1 from public.platform_admins where user_id = v_uid and revoked_at is null) then
    insert into public.platform_admins (user_id, granted_by, scope, mfa_required, reason)
    values (v_uid, v_uid, 'full', false, 'Bootstrap inicial do self-host (Dokploy)');
  end if;
end
$$;
