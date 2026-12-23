-- Sistema Malhete, 22/12, decisão do Lucas: o saldo do Tronco é uma conta só na Hospitalaria, no Painel e nos Auxílios.
-- Antes a Hospitalaria e o Painel mostravam o saldo da conta Tronco (sem o PIX que caiu no banco nem o auxílio pago por lá)
-- e os Auxílios somavam o fundo da 0125 (sem o saldo inicial nem outras despesas da conta Tronco).
-- Saldo = saldo inicial da conta Tronco + o que entrou para o Tronco em qualquer conta
--         - auxílios (Beneficência) pagos por qualquer conta - outras despesas pagas pela conta Tronco.
-- Transferência não muda o saldo: o dinheiro do Tronco só troca de lugar. Estorno tem valor negativo e se anula na soma.
create or replace function public.tronco_saldo(p_loja uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  with fundo as (
    select x.id, x.data, x.criado_em, x.tipo, x.valor, x.descricao, x.estorno_de,
           c.tipo = 'tronco' as na_conta, coalesce(k.codigo, '') = 'beneficencia' as beneficencia
    from public.lancamentos x
    join public.contas_financeiras c on c.id = x.conta_id
    left join public.categorias_financeiras k on k.id = x.categoria_id
    where x.loja_id = p_loja
      and ((x.tipo = 'receita' and (c.tipo = 'tronco' or k.codigo = 'tronco'))
        or (x.tipo = 'despesa' and (c.tipo = 'tronco' or k.codigo = 'beneficencia')))
  ), soma as (
    select coalesce((select sum(saldo_inicial) from public.contas_financeiras where loja_id = p_loja and tipo = 'tronco'), 0) as inicial,
           coalesce(sum(valor) filter (where tipo = 'receita'), 0) as entradas,
           coalesce(sum(valor) filter (where tipo = 'despesa' and beneficencia), 0) as auxilios,
           coalesce(sum(valor) filter (where tipo = 'despesa' and not beneficencia), 0) as outras
    from fundo
  )
  select jsonb_build_object(
      'inicial', s.inicial, 'entradas', s.entradas, 'auxilios', s.auxilios, 'outras', s.outras,
      'saldo', s.inicial + s.entradas - s.auxilios - s.outras,
      -- o que ficou fora da conta Tronco vai com texto neutro: a descrição do banco pode trazer o nome de quem doou
      'movimentos', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'data', m.data, 'tipo', m.tipo, 'valor', m.valor,
          'descricao', case when m.na_conta then m.descricao
                            when m.tipo = 'receita' then 'Contribuição ao Tronco'
                            else 'Auxílio pago' end) order by m.data desc, m.criado_em desc)
        from (select f.* from fundo f
              where f.estorno_de is null and not exists (select 1 from public.lancamentos e where e.estorno_de = f.id)
              order by f.data desc, f.criado_em desc limit 6) m), '[]'::jsonb))
  from soma s
  where public.tem_permissao(p_loja, 'tronco.ler') or public.tem_permissao(p_loja, 'tronco.editar')
     or public.tem_permissao(p_loja, 'tesouraria.ler')
$$;
revoke execute on function public.tronco_saldo(uuid) from public, anon;
grant execute on function public.tronco_saldo(uuid) to authenticated;
