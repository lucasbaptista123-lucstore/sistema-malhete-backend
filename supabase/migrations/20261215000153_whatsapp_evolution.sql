-- 0153 (15/12/2026): a UazAPI caiu (instâncias "hibernated"). O WhatsApp de cada Loja passa a poder ser UazAPI ou
-- Evolution API (servidor próprio da plataforma). O provedor fica na integração da Loja; o token da instância continua
-- no cofre (Vault). As funções de borda escolhem o caminho pelo provedor (functions/_shared/uazapi.ts).

alter table public.integracoes_whatsapp add column if not exists provedor text not null default 'uazapi';
do $$ begin
  alter table public.integracoes_whatsapp add constraint integracoes_whatsapp_provedor_ck check (provedor in ('uazapi', 'evolution'));
exception when duplicate_object then null; end $$;

-- credenciais com o provedor
drop function if exists public.whatsapp_credenciais(uuid);
create function public.whatsapp_credenciais(p_loja uuid)
returns table (token text, instancia text, webhook_token text, status text, provedor text)
language sql security definer set search_path = '' as $$
  select s.decrypted_secret, w.instancia, w.webhook_token, w.status, w.provedor
  from public.integracoes_whatsapp w join vault.decrypted_secrets s on s.id = w.segredo_id
  where w.loja_id = p_loja
$$;

-- salvar com o provedor (sem informar, fica o que já estava; Loja nova nasce UazAPI como antes)
drop function if exists public.whatsapp_salvar(uuid, text, text);
create function public.whatsapp_salvar(p_loja uuid, p_instancia text, p_token text, p_provedor text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v public.integracoes_whatsapp;
begin
  if p_provedor is not null and p_provedor not in ('uazapi', 'evolution') then raise exception 'provedor inválido'; end if;
  select * into v from public.integracoes_whatsapp where loja_id = p_loja;
  if v.loja_id is null then
    insert into public.integracoes_whatsapp (loja_id, instancia, segredo_id, status, provedor)
    values (p_loja, p_instancia, vault.create_secret(p_token, 'whatsapp_' || p_loja, 'Token da instância de WhatsApp da loja'),
            'conectando', coalesce(p_provedor, 'uazapi'))
    returning * into v;
  else
    perform vault.update_secret(v.segredo_id, p_token);
    update public.integracoes_whatsapp set instancia = p_instancia, status = 'conectando', ultimo_erro = null,
      provedor = coalesce(p_provedor, provedor)
    where loja_id = p_loja returning * into v;
  end if;
  return v.webhook_token;
end $$;

revoke execute on function public.whatsapp_credenciais(uuid), public.whatsapp_salvar(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.whatsapp_credenciais(uuid), public.whatsapp_salvar(uuid, text, text, text) to service_role;
