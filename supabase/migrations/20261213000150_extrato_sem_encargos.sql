-- 0150 (13/12/2026): extrato do irmão traz sem_encargos (0148), para a baixa manual não sugerir juros na diferença
-- que a Loja quis sem multa e juros próprios.
CREATE OR REPLACE FUNCTION public.extrato_irmao(p_loja uuid, p_irmao uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
        'sem_encargos', t.sem_encargos,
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
end $function$;
