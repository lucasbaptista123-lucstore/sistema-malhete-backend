-- Sistema Malhete: Lojas de qualquer Potência no cadastro (13/12, pedido do Lucas).
-- Antes só existia o GOB (orientes GOB-UF); uma Loja de Grande Loja ou da COMAB ficava gravada como GOB e o pedido de
-- placet saía "Ao Grão-Mestrado do GOB-SP, Grande Oriente do Brasil".
-- Agora: famílias de Potência (CMSB = Grandes Lojas estaduais, COMAB = Grandes Orientes independentes, Outra), um registro
-- por estado em orientes (uso interno) e lojas.potencia_nome = nome da Potência estadual como sai nos documentos
-- (obrigatório fora do GOB; no GOB em branco continua "GOB-UF, Grande Oriente do Brasil").

insert into public.potencias (sigla, nome) values
  ('CMSB', 'Confederação da Maçonaria Simbólica do Brasil'),
  ('COMAB', 'Confederação Maçônica do Brasil'),
  ('OUTRA', 'Outra Potência')
on conflict (sigla) do nothing;

insert into public.orientes (potencia_id, uf, nome)
select p.id, o.uf, p.sigla || '-' || o.uf
from public.potencias p
cross join (select distinct uf from public.orientes o join public.potencias g on g.id = o.potencia_id and g.sigla = 'GOB') o
where p.sigla in ('CMSB', 'COMAB', 'OUTRA')
on conflict (potencia_id, uf) do nothing;

alter table public.lojas add column if not exists potencia_nome text
  check (potencia_nome is null or char_length(trim(potencia_nome)) between 3 and 150);
comment on column public.lojas.potencia_nome is 'Nome da Potência estadual como sai nos documentos (fora do GOB é obrigatório).';

-- fora do GOB, a Loja precisa ter o nome da Potência (vale para criar e para trocar)
create or replace function private.validar_potencia_loja() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.potencia_nome := nullif(trim(coalesce(new.potencia_nome, '')), '');
  if new.potencia_nome is null and exists (
       select 1 from public.orientes o join public.potencias p on p.id = o.potencia_id
       where o.id = new.oriente_id and p.sigla <> 'GOB') then
    raise exception 'Informe o nome da Potência da Loja';
  end if;
  return new;
end $$;
revoke execute on function private.validar_potencia_loja from public, anon, authenticated;
drop trigger if exists validar_potencia on public.lojas;
create trigger validar_potencia before insert or update of potencia_nome, oriente_id on public.lojas
for each row execute function private.validar_potencia_loja();

drop function public.criar_loja(text, text, uuid, uuid, text, character, text, smallint, text);
create function public.criar_loja(p_nome text, p_numero text, p_oriente_id uuid, p_rito_id uuid, p_cidade text,
                                  p_uf character, p_meu_nome text, p_meu_grau smallint default 3,
                                  p_meu_cim text default null, p_potencia_nome text default null)
returns uuid language plpgsql security definer set search_path = '' as $function$
declare
  v_loja uuid;
begin
  if auth.uid() is null then
    raise exception 'Faça login para cadastrar a loja';
  end if;
  if not exists (select 1 from public.ritos where id = p_rito_id and ativo) then
    raise exception 'Rito ainda não disponível';
  end if;

  insert into public.lojas (oriente_id, rito_id, nome, numero, cidade, uf, criado_por, potencia_nome)
  values (p_oriente_id, p_rito_id, p_nome, p_numero, p_cidade,
          coalesce((select uf from public.orientes where id = p_oriente_id), p_uf), auth.uid(), p_potencia_nome)
  returning id into v_loja;

  insert into public.loja_cargos (loja_id, rito_cargo_id, codigo, nome, ordem, grau_acompanhado, permissoes)
  select v_loja, id, codigo, nome, ordem, grau_acompanhado, permissoes
  from public.rito_cargos where rito_id = p_rito_id;

  perform set_config('malhete.sistema', 'on', true);
  insert into public.irmaos (loja_id, user_id, admin_loja, admin_implantacao, nome, email, grau, cim)
  values (v_loja, auth.uid(), true, true, p_meu_nome,
          (select email from auth.users where id = auth.uid()), p_meu_grau,
          nullif(trim(coalesce(p_meu_cim, '')), ''));

  perform set_config('malhete.sistema', 'off', true);
  insert into public.assinaturas (loja_id) values (v_loja);

  return v_loja;
end $function$;
revoke execute on function public.criar_loja from public, anon;
grant execute on function public.criar_loja to authenticated;

-- documentos: fora do GOB o destinatário é a Potência da Loja
create or replace function private.dados_oficio(p_loja uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('loja', trim(l.nome) || coalesce(' nº ' || l.numero, ''), 'loja_nome', trim(l.nome), 'loja_numero', l.numero,
                            'cidade', l.cidade,
                            'oriente', case when l.potencia_nome is null then o.nome end,
                            'potencia', coalesce(l.potencia_nome, pt.nome))
  from public.lojas l
  left join public.orientes o on o.id = l.oriente_id
  left join public.potencias pt on pt.id = o.potencia_id
  where l.id = p_loja
$$;
revoke execute on function private.dados_oficio from public, anon, authenticated;

-- painel do dono: mostra o nome da Potência quando houver
CREATE OR REPLACE FUNCTION public.plataforma_loja(p_loja uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare hoje date := private.hoje_br();
begin
  if not public.eh_admin_plataforma() then raise exception 'Acesso restrito'; end if;
  return (select jsonb_build_object(
    'loja', jsonb_build_object('id', l.id, 'nome', trim(l.nome), 'numero', l.numero, 'cidade', l.cidade, 'uf', l.uf, 'cnpj', l.cnpj,
                               'criada_em', l.criado_em, 'rito', (select nome from public.ritos where id = l.rito_id),
                               'oriente', coalesce(l.potencia_nome, (select nome from public.orientes where id = l.oriente_id))),
    'assinatura', to_jsonb(a) - 'asaas_cliente_id' || jsonb_build_object('liberada', private.loja_liberada(l.id), 'cliente_asaas', a.asaas_cliente_id),
    'uso', jsonb_build_object(
      'irmaos', (select count(*) from public.irmaos where loja_id = l.id and situacao = 'ativo'),
      'com_acesso', (select count(*) from public.irmaos where loja_id = l.id and user_id is not null),
      'sessoes_90d', (select count(*) from public.sessoes where loja_id = l.id and status = 'realizada' and data > hoje - 90),
      'acessos_30d', (select count(*) from public.acessos where loja_id = l.id and em > now() - interval '30 days'),
      'usuarios_30d', (select count(distinct user_id) from public.acessos where loja_id = l.id and em > now() - interval '30 days'),
      'whatsapp', coalesce((select status from public.integracoes_whatsapp where loja_id = l.id), 'sem'),
      'asaas', exists (select 1 from public.integracoes_asaas where loja_id = l.id and ativo)),
    'contatos', (select coalesce(jsonb_agg(jsonb_build_object('cargo', c.nome, 'nome', i.nome, 'email', i.email, 'telefone', i.telefone) order by c.ordem), '[]')
                 from public.mandatos m join public.loja_cargos c on c.id = m.cargo_id join public.irmaos i on i.id = m.irmao_id
                 where m.loja_id = l.id and c.codigo in ('veneravel', 'tesoureiro') and current_date between m.inicio and m.fim),
    'usuarios', (select coalesce(jsonb_agg(x order by x.ultimo desc nulls last), '[]') from (
                 select u.email, max(ac.em) as ultimo, count(ac.id) filter (where ac.em > now() - interval '30 days') as acessos_30d
                 from public.irmaos i join auth.users u on u.id = i.user_id left join public.acessos ac on ac.user_id = u.id and ac.loja_id = l.id
                 where i.loja_id = l.id group by u.email) x),
    'acessos_dia', (select jsonb_agg(jsonb_build_object('dia', d::date,
                      'acessos', (select count(*) from public.acessos where loja_id = l.id and (em at time zone 'America/Sao_Paulo')::date = d::date)) order by d)
                    from generate_series(hoje - 29, hoje, interval '1 day') d),
    'faturas', (select coalesce(jsonb_agg(to_jsonb(f) order by f.vencimento desc), '[]') from public.faturas_plataforma f where f.loja_id = l.id),
    'historico', (select coalesce(jsonb_agg(jsonb_build_object('em', g.em, 'acao', g.depois) order by g.em desc), '[]')
                  from public.audit_log g where g.loja_id = l.id and g.tabela = 'assinaturas'))
  from public.lojas l left join public.assinaturas a on a.loja_id = l.id where l.id = p_loja);
end $function$;
