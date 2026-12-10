-- 0138 (10/12): Tronco anônimo também na fila de avisos e na auditoria.
-- O levantamento da repaginada achou dois lugares onde dava para saber quem deu quanto ao Tronco:
--  1) notificacoes: o agradecimento ("Recebemos sua contribuição de R$ X ao Tronco") fica gravado com o irmão e a
--     contribuição; Venerável, Secretário, Tesoureiro, Orador e Comissão de Finanças liam a fila inteira.
--  2) audit_log: a auditoria de tronco_contribuicoes guardava a linha com irmao_id e o usuário que informou, e a dos
--     lançamentos do Tronco guardava o irmão de antes da anonimização (0099/0118/0122).
-- Agora: aviso ligado a contribuição do Tronco é sigiloso (só o próprio irmão lê); a auditoria do Tronco não guarda
-- irmão nem usuário; o que já estava gravado é limpo.

-- 1) avisos sigilosos
alter table public.notificacoes add column if not exists sigilosa boolean not null default false;

create or replace function private.notificacao_sigilosa() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (new.referencia is not null and exists (select 1 from public.tronco_contribuicoes c where c.id = new.referencia))
     or new.mensagem ~* 'contribui[cç][aã]o de .* ao Tronco' then
    new.sigilosa := true;
  end if;
  return new;
end $$;
revoke execute on function private.notificacao_sigilosa() from public, anon, authenticated;

drop trigger if exists aa_sigilosa on public.notificacoes;
create trigger aa_sigilosa before insert or update of referencia, mensagem on public.notificacoes
  for each row execute function private.notificacao_sigilosa();

update public.notificacoes n set sigilosa = true
where not n.sigilosa
  and ((n.referencia is not null and exists (select 1 from public.tronco_contribuicoes c where c.id = n.referencia))
       or n.mensagem ~* 'contribui[cç][aã]o de .* ao Tronco');

drop policy if exists le on public.notificacoes;
create policy le on public.notificacoes for select to authenticated
  using (irmao_id = (select public.meu_irmao_id(loja_id))
         or (not sigilosa
             and ((select public.whatsapp_pode_configurar(loja_id))
                  or (select public.tem_permissao(loja_id, 'tesouraria.ler')))));

-- 2) auditoria sem irmão no Tronco
create or replace function private.lancamento_do_tronco(p_linha jsonb) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.categorias_financeiras k where k.id = (p_linha->>'categoria_id')::uuid and k.codigo = 'tronco')
      or exists (select 1 from public.contas_financeiras c where c.id = (p_linha->>'conta_id')::uuid and c.tipo = 'tronco')
$$;
revoke execute on function private.lancamento_do_tronco(jsonb) from public, anon, authenticated;

create or replace function public.registrar_auditoria() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_linha jsonb := to_jsonb(coalesce(new, old));
  v_so_hora constant text[] := array['atualizado_em', 'ultima_sincronizacao'];
  v_antes jsonb;
  v_depois jsonb;
  v_tronco boolean;
begin
  if tg_op = 'UPDATE' and (to_jsonb(old) - v_so_hora) = (to_jsonb(new) - v_so_hora) then
    return new;
  end if;
  v_antes := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  v_depois := case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end;
  v_tronco := tg_table_name = 'tronco_contribuicoes'
    or (tg_table_name = 'lancamentos'
        and (private.lancamento_do_tronco(coalesce(v_depois, '{}'::jsonb)) or private.lancamento_do_tronco(coalesce(v_antes, '{}'::jsonb))));
  if v_tronco then
    v_antes := v_antes - 'irmao_id';
    v_depois := v_depois - 'irmao_id';
  end if;
  insert into public.audit_log (loja_id, user_id, tabela, registro_id, acao, antes, depois)
  values (
    case when tg_table_name = 'lojas' then (v_linha->>'id')::uuid else (v_linha->>'loja_id')::uuid end,
    case when tg_table_name = 'tronco_contribuicoes' then null else auth.uid() end,
    tg_table_name,
    (v_linha->>'id')::uuid,
    lower(tg_op),
    v_antes,
    v_depois
  );
  return coalesce(new, old);
end $$;

-- 3) limpar o que já estava gravado
update public.audit_log
set antes = antes - 'irmao_id', depois = depois - 'irmao_id', user_id = null
where tabela = 'tronco_contribuicoes';

update public.audit_log a
set antes = a.antes - 'irmao_id', depois = a.depois - 'irmao_id'
where a.tabela = 'lancamentos'
  and (coalesce(a.antes, '{}'::jsonb) ? 'irmao_id' or coalesce(a.depois, '{}'::jsonb) ? 'irmao_id')
  and (private.lancamento_do_tronco(coalesce(a.depois, '{}'::jsonb)) or private.lancamento_do_tronco(coalesce(a.antes, '{}'::jsonb)));
