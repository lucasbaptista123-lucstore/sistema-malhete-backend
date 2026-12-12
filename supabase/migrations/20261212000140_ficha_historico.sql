-- 0140 (12/12): histórico do irmão na ficha (repaginada).
-- Regra do Lucas (10/12): o histórico é visto pelo próprio irmão e pelos responsáveis. Frequência: Chanceler,
-- Tesoureiro e Venerável. Pedidos e requisições: Secretário e Venerável. Trabalhos: o próprio irmão e o Venerável.
-- Cargos exercidos: qualquer irmão da Loja (é público dentro da Loja). As contas NÃO entram aqui: ficam em
-- Minhas finanças (o irmão) e em Tesouraria → Extrato por irmão (0139).
-- Os cargos são conferidos pelas permissões que só o cargo tem (chancelaria.editar, tesouraria.editar,
-- secretaria.editar) e loja.config (Venerável), não pelas de leitura, que hoje alcançam Orador e Comissões.

create or replace function public.ficha_historico(p_loja uuid, p_irmao uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_proprio boolean;
  v_freq boolean;
  v_ped boolean;
  v_trab boolean;
  v_grau smallint;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  select i.grau into v_grau from public.irmaos i where i.id = p_irmao and i.loja_id = p_loja;
  if not found or (select public.meu_irmao_id(p_loja)) is null then
    raise exception 'Irmão não encontrado nesta Loja.' using errcode = '42501';
  end if;
  v_proprio := p_irmao = (select public.meu_irmao_id(p_loja));
  v_freq := v_proprio or public.tem_permissao(p_loja, 'chancelaria.editar')
         or public.tem_permissao(p_loja, 'tesouraria.editar') or public.tem_permissao(p_loja, 'loja.config');
  v_ped := v_proprio or public.tem_permissao(p_loja, 'secretaria.editar') or public.tem_permissao(p_loja, 'loja.config');
  v_trab := v_proprio or public.tem_permissao(p_loja, 'loja.config');

  return jsonb_build_object(
    've', jsonb_build_object('frequencia', v_freq, 'pedidos', v_ped, 'trabalhos', v_trab),
    'cargos', coalesce((
      select jsonb_agg(jsonb_build_object('cargo', c.nome, 'gestao', g.nome, 'inicio', m.inicio, 'fim', m.fim)
                       order by m.inicio desc)
      from public.mandatos m
      join public.loja_cargos c on c.id = m.cargo_id
      left join public.gestoes g on g.id = m.gestao_id
      where m.loja_id = p_loja and m.irmao_id = p_irmao and m.inicio <= v_hoje
    ), '[]'::jsonb),
    'frequencia', case when v_freq then jsonb_build_object(
      'resumo', private.frequencia_12m(p_irmao),
      'sessoes', coalesce((
        select jsonb_agg(jsonb_build_object(
                 'id', s.id, 'data', s.data, 'tipo', s.tipo, 'grau', s.grau, 'modalidade', s.modalidade,
                 'situacao', coalesce(p.situacao, 'sem registro'),
                 'justificativa', case when p.situacao = 'justificada' then p.justificativa end)
               order by s.data desc)
        from public.sessoes s
        left join public.presencas p on p.sessao_id = s.id and p.irmao_id = p_irmao
        where s.loja_id = p_loja and s.status = 'realizada' and s.grau <= v_grau
          and s.data > v_hoje - interval '12 months' and s.data <= v_hoje
      ), '[]'::jsonb)) end,
    'pedidos', case when v_ped then coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', d.id, 'tipo', d.tipo, 'documento', td.nome, 'motivo', d.motivo, 'inicio', d.inicio,
               'fim', d.fim, 'status', d.status, 'criado_em', d.criado_em, 'decidido_em', d.decidido_em)
             order by d.criado_em desc)
      from public.pedidos d
      left join public.tipos_documento td on td.id = d.tipo_documento_id
      where d.loja_id = p_loja and d.irmao_id = p_irmao
    ), '[]'::jsonb) end,
    'trabalhos', case when v_trab then coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', t.id, 'titulo', t.titulo, 'grau', t.grau, 'status', t.status,
               'enviado_em', t.enviado_em, 'avaliado_em', t.avaliado_em)
             order by coalesce(t.enviado_em, t.atualizado_em) desc nulls last)
      from public.trabalhos t
      where t.loja_id = p_loja and t.irmao_id = p_irmao
    ), '[]'::jsonb) end
  );
end $$;
revoke execute on function public.ficha_historico(uuid, uuid) from public, anon;
grant execute on function public.ficha_historico(uuid, uuid) to authenticated;
