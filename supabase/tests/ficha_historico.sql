-- 0140: histórico na ficha. Cargos para todos; frequência para o próprio, Chanceler, Tesoureiro e Venerável;
-- pedidos para o próprio, Secretário e Venerável; trabalhos para o próprio e o Venerável. Outro irmão: só cargos.
do $$
declare
  vm uuid := gen_random_uuid(); ch uuid := gen_random_uuid(); se uuid := gen_random_uuid(); ir uuid := gen_random_uuid();
  ot uuid := gen_random_uuid();
  l uuid; i_ch uuid; i_se uuid; i_ir uuid; i_ot uuid; g uuid; s1 uuid; j jsonb;
begin
  insert into auth.users (id, email, aud, role) values
    (vm, 'fhvm@t.com', 'authenticated', 'authenticated'), (ch, 'fhch@t.com', 'authenticated', 'authenticated'),
    (se, 'fhse@t.com', 'authenticated', 'authenticated'), (ir, 'fhir@t.com', 'authenticated', 'authenticated'),
    (ot, 'fhot@t.com', 'authenticated', 'authenticated');
  perform set_config('request.jwt.claims', json_build_object('sub', vm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  l := public.criar_loja('Loja Ficha', '8', (select id from public.orientes where nome = 'GOB-SP'), (select id from public.ritos where sigla = 'REAA'), 'X', 'SP', 'Venerável');
  insert into public.irmaos (loja_id, user_id, nome, grau, cim, data_iniciacao, cpf, email) values (l, ch, 'Chanceler Fh', 3, 'FH1', '2015-01-01', '39053344705', 'fhch@teste.com') returning id into i_ch;
  insert into public.irmaos (loja_id, user_id, nome, grau, cim, data_iniciacao, cpf, email) values (l, se, 'Secretario Fh', 3, 'FH2', '2015-01-01', '86288366757', 'fhse@teste.com') returning id into i_se;
  insert into public.irmaos (loja_id, user_id, nome, grau, cim, data_iniciacao, cpf, email) values (l, ir, 'Irmao Fh', 3, 'FH3', '2018-01-01', '00000014575', 'fhir@teste.com') returning id into i_ir;
  insert into public.irmaos (loja_id, user_id, nome, grau, cim, data_iniciacao, email) values (l, ot, 'Outro Fh', 2, 'FH4', '2021-01-01', 'fhot@teste.com') returning id into i_ot;
  insert into public.gestoes (loja_id, nome, inicio, fim) values (l, 'G', current_date - 60, current_date + 300) returning id into g;
  insert into public.mandatos (loja_id, gestao_id, irmao_id, cargo_id, inicio, fim)
    select l, g, i_ch, c.id, current_date - 60, current_date + 300 from public.loja_cargos c where c.loja_id = l and c.codigo = 'chanceler';
  insert into public.mandatos (loja_id, gestao_id, irmao_id, cargo_id, inicio, fim)
    select l, g, i_se, c.id, current_date - 60, current_date + 300 from public.loja_cargos c where c.loja_id = l and c.codigo = 'secretario';
  reset role;
  -- uma sessão realizada com o irmão presente, um pedido e um trabalho dele (dados diretos, sem gatilhos de tela)
  insert into public.sessoes (loja_id, tipo, grau, data, status) values (l, 'ordinaria', 1, current_date - 7, 'realizada') returning id into s1;
  insert into public.presencas (loja_id, sessao_id, irmao_id, situacao) values (l, s1, i_ir, 'presente');
  insert into public.pedidos (loja_id, irmao_id, tipo, motivo, status) values (l, i_ir, 'documento', 'teste', 'pendente');

  -- o próprio irmão vê tudo
  perform set_config('request.jwt.claims', json_build_object('sub', ir, 'role', 'authenticated')::text, true);
  -- o trabalho é gravado com o autor da sessão (gatilho), então entra já como o irmão
  insert into public.trabalhos (loja_id, irmao_id, grau, titulo, texto, status) values (l, i_ir, 3, 'Trabalho Fh', 'texto', 'enviado');
  set local role authenticated;
  j := public.ficha_historico(l, i_ir);
  if not ((j->'ve'->>'frequencia')::boolean and (j->'ve'->>'pedidos')::boolean and (j->'ve'->>'trabalhos')::boolean) then raise exception 'FALHOU: próprio (%)', j->'ve'; end if;
  if jsonb_array_length(j->'frequencia'->'sessoes') <> 1 or j->'frequencia'->'sessoes'->0->>'situacao' <> 'presente' then raise exception 'FALHOU: sessões (%)', j->'frequencia'; end if;
  if jsonb_array_length(j->'pedidos') <> 1 or jsonb_array_length(j->'trabalhos') <> 1 then raise exception 'FALHOU: pedidos/trabalhos (%)', j; end if;
  reset role;

  -- outro irmão: só os cargos
  perform set_config('request.jwt.claims', json_build_object('sub', ot, 'role', 'authenticated')::text, true);
  set local role authenticated;
  j := public.ficha_historico(l, i_ch);
  if j->'frequencia' <> 'null'::jsonb or j->'pedidos' <> 'null'::jsonb or j->'trabalhos' <> 'null'::jsonb then raise exception 'FALHOU: outro irmão viu demais (%)', j; end if;
  if jsonb_array_length(j->'cargos') <> 1 then raise exception 'FALHOU: cargos do Chanceler (%)', j->'cargos'; end if;
  reset role;

  -- Chanceler: frequência sim, pedidos e trabalhos não
  perform set_config('request.jwt.claims', json_build_object('sub', ch, 'role', 'authenticated')::text, true);
  set local role authenticated;
  j := public.ficha_historico(l, i_ir);
  if not (j->'ve'->>'frequencia')::boolean or (j->'ve'->>'pedidos')::boolean or (j->'ve'->>'trabalhos')::boolean then raise exception 'FALHOU: Chanceler (%)', j->'ve'; end if;
  if j->'pedidos' <> 'null'::jsonb then raise exception 'FALHOU: Chanceler leu pedidos'; end if;
  reset role;

  -- Secretário: pedidos sim, frequência e trabalhos não
  perform set_config('request.jwt.claims', json_build_object('sub', se, 'role', 'authenticated')::text, true);
  set local role authenticated;
  j := public.ficha_historico(l, i_ir);
  if (j->'ve'->>'frequencia')::boolean or not (j->'ve'->>'pedidos')::boolean or (j->'ve'->>'trabalhos')::boolean then raise exception 'FALHOU: Secretário (%)', j->'ve'; end if;
  reset role;

  -- Venerável: tudo
  perform set_config('request.jwt.claims', json_build_object('sub', vm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  j := public.ficha_historico(l, i_ir);
  if not ((j->'ve'->>'frequencia')::boolean and (j->'ve'->>'pedidos')::boolean and (j->'ve'->>'trabalhos')::boolean) then raise exception 'FALHOU: Venerável (%)', j->'ve'; end if;
  reset role;

  raise notice 'OK ficha_historico';
  raise exception 'ROLLBACK_OK';
end $$;
