-- 0139 (11/12): extrato do irmão para a repaginada.
-- Pedido do Lucas (10/12): as contas do irmão ficam num lugar só. O irmão vê as dele em "Minhas finanças"; o
-- Tesoureiro e o Venerável veem as de cada irmão em Tesouraria → "Extrato por irmão". Em cada conta: situação,
-- quando foi gerada, quando e como foi paga, quem deu a baixa e quanto foi de multa e juros.
-- Antes, o irmão só lia o recibo de uma conta por vez (recibo_titulo): os lançamentos são da Tesouraria.
-- O Tronco nunca aparece (não vira conta do irmão e é anônimo).

-- forma de pagamento como o irmão entende: dinheiro, PIX, boleto, cartão ou a conta em que caiu
create or replace function private.forma_pagamento(p_conta_tipo text, p_conta_nome text, p_asaas_forma text, p_documento text)
returns text language sql immutable set search_path = '' as $$
  select case
    when p_conta_tipo = 'caixa' then 'Dinheiro'
    when upper(coalesce(p_asaas_forma, '')) = 'PIX' then 'PIX'
    when upper(coalesce(p_asaas_forma, '')) = 'BOLETO' then 'Boleto'
    when upper(coalesce(p_asaas_forma, '')) in ('CREDIT_CARD', 'DEBIT_CARD') then 'Cartão'
    when coalesce(p_documento, '') like 'pay\_%' then 'PIX'
    else 'Depósito em ' || coalesce(p_conta_nome, 'conta')
  end
$$;
revoke execute on function private.forma_pagamento(text, text, text, text) from public, anon, authenticated;

-- tipo da conta para o filtro: Mensalidade, Captação, Taxa ou Outra conta
create or replace function private.tipo_conta_irmao(p_codigo text)
returns text language sql immutable set search_path = '' as $$
  select case
    when p_codigo = 'mensalidades' then 'Mensalidade'
    when p_codigo = 'captacao' then 'Captação'
    when p_codigo in ('taxas_gob', 'taxas_graus', 'joias') then 'Taxa'
    else 'Outra conta'
  end
$$;
revoke execute on function private.tipo_conta_irmao(text) from public, anon, authenticated;

-- quem pode ver o financeiro de um irmão: ele mesmo ou quem lê a Tesouraria
create or replace function private.ve_financeiro_irmao(p_loja uuid, p_irmao uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_irmao = (select public.meu_irmao_id(p_loja))
      or public.tem_permissao(p_loja, 'tesouraria.ler')
$$;
revoke execute on function private.ve_financeiro_irmao(uuid, uuid) from public, anon, authenticated;

-- todas as contas do irmão (não canceladas), da mais nova para a mais antiga, com os pagamentos de cada uma
create or replace function public.extrato_irmao(p_loja uuid, p_irmao uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.ve_financeiro_irmao(p_loja, p_irmao) then
    raise exception 'Sem permissão para ver as contas deste irmão.' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(c order by (c->>'vencimento') desc, c->>'descricao')
    from (
      select jsonb_build_object(
        'id', t.id,
        'descricao', t.descricao,
        'tipo', private.tipo_conta_irmao(k.codigo),
        'categoria', k.nome,
        'valor', t.valor,
        'valor_pago', t.valor_pago,
        'saldo', t.saldo,
        'vencimento', t.vencimento,
        'competencia', t.competencia,
        'situacao', t.situacao,
        'origem', t.origem,
        'parcela', t.parcela,
        'total_parcelas', t.total_parcelas,
        'gerada_em', t.criado_em,
        'gerada_por', case
          when t.criado_por is null then 'sistema'
          when g.id = p_irmao then 'irmao'
          else 'tesouraria' end,
        'asaas_status', t.asaas_status,
        'pagamentos', coalesce((
          select jsonb_agg(jsonb_build_object(
              'data', l.data,
              'valor', l.valor,
              'abatimento', coalesce(l.abatimento, l.valor),
              'encargos', greatest(l.valor - coalesce(l.abatimento, l.valor), 0),
              'forma', private.forma_pagamento(cf.tipo, cf.nome, t.asaas_forma, l.documento),
              'baixa', case
                when l.criado_por is null then 'automatica'
                else coalesce((select b.nome from public.irmaos b
                               where b.loja_id = t.loja_id and b.user_id = l.criado_por limit 1), 'Tesouraria') end
            ) order by l.data)
          from public.lancamentos l
          join public.contas_financeiras cf on cf.id = l.conta_id
          where l.titulo_id = t.id
            and l.estorno_de is null
            and not exists (select 1 from public.lancamentos e where e.estorno_de = l.id)
        ), '[]'::jsonb)
      ) c
      from public.titulos_situacao t
      join public.categorias_financeiras k on k.id = t.categoria_id
      left join public.irmaos g on g.loja_id = t.loja_id and g.user_id = t.criado_por
      where t.loja_id = p_loja
        and t.irmao_id = p_irmao
        and t.natureza = 'receber'
        and not t.cancelado
        and k.codigo <> 'tronco'
    ) x
  ), '[]'::jsonb);
end $$;
revoke execute on function public.extrato_irmao(uuid, uuid) from public, anon;
grant execute on function public.extrato_irmao(uuid, uuid) to authenticated;

-- lista da Tesouraria → Extrato por irmão: um resumo por irmão (vencido, em aberto, pago no ano, último pagamento)
create or replace function public.extrato_resumo(p_loja uuid, p_ano int default extract(year from current_date)::int)
returns table (
  irmao_id uuid, nome text, grau int, mestre_instalado boolean, situacao text,
  vencido numeric, n_vencidas int, em_aberto numeric, pago_ano numeric, ultimo_pagamento date
) language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.tem_permissao(p_loja, 'tesouraria.ler') then
    raise exception 'Sem permissão para ver a Tesouraria.' using errcode = '42501';
  end if;
  return query
  select i.id, i.nome::text, i.grau::int, coalesce(i.mestre_instalado, false), i.situacao::text,
    coalesce(sum(t.saldo) filter (where t.saldo > 0 and t.vencimento < current_date), 0),
    (count(*) filter (where t.saldo > 0 and t.vencimento < current_date))::int,
    coalesce(sum(t.saldo) filter (where t.saldo > 0), 0),
    coalesce((select sum(l.valor) from public.lancamentos l
              join public.titulos t2 on t2.id = l.titulo_id
              where t2.irmao_id = i.id and t2.loja_id = p_loja and l.estorno_de is null
                and not exists (select 1 from public.lancamentos e where e.estorno_de = l.id)
                and extract(year from l.data) = p_ano), 0),
    (select max(l.data) from public.lancamentos l
       join public.titulos t2 on t2.id = l.titulo_id
       where t2.irmao_id = i.id and t2.loja_id = p_loja and l.estorno_de is null
         and not exists (select 1 from public.lancamentos e where e.estorno_de = l.id))
  from public.irmaos i
  left join public.titulos_situacao t
    on t.irmao_id = i.id and t.loja_id = p_loja and t.natureza = 'receber' and not t.cancelado
  where i.loja_id = p_loja
    and (i.situacao in ('ativo', 'licenciado', 'irregular') or t.id is not null)
  group by i.id, i.nome, i.grau, i.mestre_instalado, i.situacao;
end $$;
revoke execute on function public.extrato_resumo(uuid, int) from public, anon;
grant execute on function public.extrato_resumo(uuid, int) to authenticated;
