-- PIX numa página do sistema (12/12, irmãos Marcelo e João Paulo: "o PIX não funciona").
-- O botão "Copiar código PIX" chega apagado em vários celulares. A reserva era o código sozinho numa mensagem de texto,
-- mas o copia e cola das cobranças do Asaas tem um endereço dentro (pix.asaas.com/qr/cobv/…): o WhatsApp marca como
-- link, o irmão toca e o celular abre um "site" que não existe (print do Lucas). Agora a reserva é um link para
-- /pix/<token>, uma página sem login com o QR, o valor e o botão de copiar. Vale 7 dias.
-- `pix_links` só o servidor grava (sem política); `pix_link(token)` é o que a página lê (anon).

create table public.pix_links (
  token text primary key default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  loja_id uuid not null references public.lojas(id) on delete cascade,
  codigo text not null,
  valor numeric(12,2) not null check (valor > 0),
  descricao text,
  criado_em timestamptz not null default now(),
  expira_em timestamptz not null default now() + interval '7 days'
);
create index on public.pix_links (loja_id);
create index on public.pix_links (expira_em);
alter table public.pix_links enable row level security;   -- sem política: só as funções

/** Cria o link da página do PIX e devolve o endereço completo (só o servidor: whatsapp-webhook). */
create function public.pix_link_criar(p_loja uuid, p_codigo text, p_valor numeric, p_descricao text default null)
returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_token text;
begin
  if coalesce(trim(p_codigo), '') = '' or coalesce(p_valor, 0) <= 0 then return null; end if;
  insert into public.pix_links (loja_id, codigo, valor, descricao)
  values (p_loja, trim(p_codigo), round(p_valor, 2), nullif(left(trim(coalesce(p_descricao, '')), 120), ''))
  returning token into v_token;
  return private.link_app('/pix/' || v_token);
end $$;
revoke execute on function public.pix_link_criar(uuid, text, numeric, text) from public, anon, authenticated;
grant execute on function public.pix_link_criar(uuid, text, numeric, text) to service_role;

/** O que a página /pix/<token> mostra. Sem nome de irmão: só a Loja, o valor, a descrição e o código. */
create function public.pix_link(p_token text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce((
    select case when p.expira_em < now()
      then jsonb_build_object('valido', false, 'vencido', true, 'loja', l.nome)
      else jsonb_build_object('valido', true, 'loja', l.nome, 'valor', p.valor, 'descricao', p.descricao,
                              'codigo', p.codigo, 'expira_em', p.expira_em)
    end
    from public.pix_links p join public.lojas l on l.id = p.loja_id
    where p.token = p_token), jsonb_build_object('valido', false))
$$;
revoke execute on function public.pix_link(text) from public;
grant execute on function public.pix_link(text) to anon, authenticated;

-- limpeza diária: link vencido há mais de 30 dias não guarda informação (o pagamento fica no lançamento)
create or replace function private.limpar_dados_inuteis() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_so_hora constant text[] := array['atualizado_em', 'ultima_sincronizacao'];
  n_aud int; n_rot int; n_imp int; n_wpp int; n_pix int;
begin
  delete from public.audit_log
  where acao = 'update' and antes is not null and depois is not null
    and (antes - v_so_hora) = (depois - v_so_hora);
  get diagnostics n_aud = row_count;

  delete from cron.job_run_details where end_time < now() - interval '7 days';
  get diagnostics n_rot = row_count;

  delete from public.extrato_importacoes e
  where e.origem = 'asaas' and e.novos = 0 and e.criado_em < now() - interval '30 days'
    and not exists (select 1 from public.extrato_itens i where i.importacao_id = e.id)
    and e.id is distinct from (
      select u.id from public.extrato_importacoes u
      where u.conta_id = e.conta_id and u.saldo_banco is not null
      order by u.saldo_em desc, u.criado_em desc
      limit 1);
  get diagnostics n_imp = row_count;

  delete from public.whatsapp_mensagens where recebida_em < now() - interval '30 days';
  get diagnostics n_wpp = row_count;

  delete from public.pix_links where expira_em < now() - interval '30 days';
  get diagnostics n_pix = row_count;

  return jsonb_build_object('auditoria_vazia', n_aud, 'historico_rotinas', n_rot,
                            'leituras_asaas_sem_novidade', n_imp, 'marcas_whatsapp', n_wpp, 'links_pix', n_pix);
end $$;
revoke all on function private.limpar_dados_inuteis() from public, anon, authenticated;
