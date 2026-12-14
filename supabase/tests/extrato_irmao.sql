-- 0139: extrato do irmão. O próprio irmão e a Tesouraria leem; outro irmão não. Pagamento traz data, forma,
-- multa e juros e quem deu a baixa. Resumo por irmão só para a Tesouraria.
do $$
declare
  vm uuid := gen_random_uuid(); te uuid := gen_random_uuid(); ir uuid := gen_random_uuid(); ot uuid := gen_random_uuid();
  l uuid; i_te uuid; i_ir uuid; i_ot uuid; g uuid; v_caixa uuid; v_tit uuid; j jsonb; n int; ok boolean;
begin
  insert into auth.users (id, email, aud, role) values
    (vm, 'exvm@t.com', 'authenticated', 'authenticated'), (te, 'exte@t.com', 'authenticated', 'authenticated'),
    (ir, 'exir@t.com', 'authenticated', 'authenticated'), (ot, 'exot@t.com', 'authenticated', 'authenticated');
  perform set_config('request.jwt.claims', json_build_object('sub', vm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  l := public.criar_loja('Loja Extrato', '9', (select id from public.orientes where nome = 'GOB-SP'), (select id from public.ritos where sigla = 'REAA'), 'X', 'SP', 'Venerável');
  insert into public.irmaos (loja_id, user_id, nome, grau, cim, data_iniciacao, cpf, email) values (l, te, 'Tesoureiro Ex', 3, 'EX1', '2015-01-01', '39053344705', 'exte@teste.com') returning id into i_te;
  insert into public.irmaos (loja_id, user_id, nome, grau, cim, data_iniciacao, cpf, email) values (l, ir, 'Irmão Extrato', 3, 'EX2', '2018-01-01', '86288366757', 'exir@teste.com') returning id into i_ir;
  insert into public.irmaos (loja_id, user_id, nome, grau, cim, data_iniciacao, cpf, email) values (l, ot, 'Outro Irmão', 2, 'EX3', '2021-01-01', '00000014575', 'exot@teste.com') returning id into i_ot;
  insert into public.gestoes (loja_id, nome, inicio, fim) values (l, 'G', current_date - 60, current_date + 300) returning id into g;
  insert into public.mandatos (loja_id, gestao_id, irmao_id, cargo_id, inicio, fim)
    select l, g, i_te, c.id, current_date - 60, current_date + 300 from public.loja_cargos c where c.loja_id = l and c.codigo = 'tesoureiro';
  reset role;

  -- o Tesoureiro gera as mensalidades do mês (vencidas há 10 dias) e recebe a do irmão em dinheiro, com R$ 5 de juros
  perform set_config('request.jwt.claims', json_build_object('sub', te, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select id into v_caixa from public.contas_financeiras where loja_id = l and tipo = 'caixa';
  perform public.gerar_mensalidades(l, date_trunc('month', current_date)::date, 100, current_date - 10);
  select id into v_tit from public.titulos where irmao_id = i_ir;
  perform public.baixar_titulo(v_tit, v_caixa, current_date, 100, 5);
  reset role;

  -- o próprio irmão lê o extrato dele
  perform set_config('request.jwt.claims', json_build_object('sub', ir, 'role', 'authenticated')::text, true);
  set local role authenticated;
  j := public.extrato_irmao(l, i_ir);
  if jsonb_array_length(j) <> 1 then raise exception 'FALHOU: o irmão devia ver 1 conta (%)', j; end if;
  if j->0->>'situacao' <> 'pago' or j->0->>'tipo' <> 'Mensalidade' then raise exception 'FALHOU: situação/tipo (%)', j->0; end if;
  if j->0->'pagamentos'->0->>'forma' <> 'Dinheiro' then raise exception 'FALHOU: forma (%)', j->0->'pagamentos'; end if;
  if (j->0->'pagamentos'->0->>'encargos')::numeric <> 5 then raise exception 'FALHOU: multa e juros (%)', j->0->'pagamentos'; end if;
  if j->0->'pagamentos'->0->>'baixa' <> 'Tesoureiro Ex' then raise exception 'FALHOU: quem deu a baixa (%)', j->0->'pagamentos'; end if;
  -- e não lê o de outro irmão nem o resumo da Tesouraria
  ok := false;
  begin perform public.extrato_irmao(l, i_ot); exception when insufficient_privilege then ok := true; end;
  if not ok then raise exception 'FALHOU: irmão leu o extrato de outro irmão'; end if;
  ok := false;
  begin perform * from public.extrato_resumo(l); exception when insufficient_privilege then ok := true; end;
  if not ok then raise exception 'FALHOU: irmão leu o resumo da Tesouraria'; end if;
  reset role;

  -- a Tesouraria lê o extrato de qualquer irmão e o resumo
  perform set_config('request.jwt.claims', json_build_object('sub', te, 'role', 'authenticated')::text, true);
  set local role authenticated;
  j := public.extrato_irmao(l, i_ot);
  if jsonb_array_length(j) <> 1 or j->0->>'situacao' <> 'atrasado' then raise exception 'FALHOU: Tesoureiro vendo o outro irmão (%)', j; end if;
  select count(*) into n from public.extrato_resumo(l) r where r.irmao_id = i_ot and r.n_vencidas = 1 and r.vencido = 100;
  if n <> 1 then raise exception 'FALHOU: resumo do outro irmão'; end if;
  select count(*) into n from public.extrato_resumo(l) r where r.irmao_id = i_ir and r.pago_ano = 105 and r.em_aberto = 0 and r.ultimo_pagamento = current_date;
  if n <> 1 then raise exception 'FALHOU: resumo do irmão que pagou'; end if;
  reset role;

  -- o Venerável (*) também lê
  perform set_config('request.jwt.claims', json_build_object('sub', vm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  j := public.extrato_irmao(l, i_ir);
  if jsonb_array_length(j) <> 1 then raise exception 'FALHOU: Venerável não leu'; end if;
  reset role;

  raise notice 'OK extrato_irmao';
  raise exception 'ROLLBACK_OK';
end $$;
