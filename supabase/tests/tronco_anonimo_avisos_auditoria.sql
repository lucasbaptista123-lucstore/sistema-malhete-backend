-- 0138: o agradecimento do Tronco só o próprio irmão lê; a auditoria do Tronco não guarda o irmão nem quem informou.
-- Os outros avisos (cobrança) continuam visíveis para a Tesouraria.
do $$
declare vm uuid := gen_random_uuid(); te uuid := gen_random_uuid(); ir uuid := gen_random_uuid(); l uuid; i_te uuid; i_ir uuid; g uuid;
  c uuid; n int;
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at) values
    (vm, 'tbvm@t.com', 'authenticated', 'authenticated', now()), (te, 'tbte@t.com', 'authenticated', 'authenticated', now()), (ir, 'tbir@t.com', 'authenticated', 'authenticated', now());
  perform set_config('request.jwt.claims', json_build_object('sub', vm, 'role', 'authenticated')::text, true);
  set local role authenticated;
  l := public.criar_loja('Loja Tronco B', '8', (select id from public.orientes where nome = 'GOB-SP'), (select id from public.ritos where sigla = 'REAA'), 'X', 'SP', 'Venerável');
  insert into public.irmaos (loja_id, user_id, nome, grau, cim, data_iniciacao, cpf, email) values (l, te, 'Tesoureiro Tb', 3, 'TB1', '2015-01-01', '39053344705', 'tbte@teste.com') returning id into i_te;
  insert into public.irmaos (loja_id, user_id, nome, grau, cim, data_iniciacao, cpf, email) values (l, ir, 'Irmão Doador B', 2, 'TB2', '2020-01-01', '86288366757', 'tbir@teste.com') returning id into i_ir;
  insert into public.gestoes (loja_id, nome, inicio, fim) values (l, 'G', current_date - 1, current_date + 300) returning id into g;
  insert into public.mandatos (loja_id, gestao_id, irmao_id, cargo_id, inicio, fim)
    select l, g, i_te, cg.id, current_date - 1, current_date + 300 from public.loja_cargos cg where cg.loja_id = l and cg.codigo = 'tesoureiro';
  reset role;

  -- o irmão informa a contribuição pelo app
  perform set_config('request.jwt.claims', json_build_object('sub', ir, 'role', 'authenticated')::text, true);
  set local role authenticated;
  insert into public.tronco_contribuicoes (loja_id, irmao_id, valor, txid, status) values (l, i_ir, 50, 'TRONCOB1', 'informada') returning id into c;
  reset role;

  -- o Tesoureiro confirma (gera lançamento e agradecimento)
  perform set_config('request.jwt.claims', json_build_object('sub', te, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.decidir_tronco(c, true, current_date);
  reset role;

  -- o agradecimento, como o reconhecimento do PIX grava (private.notificar só grava com os avisos ligados),
  -- e um aviso comum, para conferir que a Tesouraria continua vendo
  insert into public.notificacoes (loja_id, irmao_id, tipo, referencia, mensagem) values
    (l, i_ir, 'baixa', c, 'Olá, Irmão! Recebemos sua contribuição de R$ 50,00 ao Tronco de Beneficência. Obrigado.'),
    (l, i_ir, 'cobranca', null, 'Mensalidade de dezembro vence em 10/12.');

  if not (select bool_and(sigilosa) from public.notificacoes where irmao_id = i_ir and mensagem ilike '%Tronco%') then
    raise exception 'FALHOU: agradecimento do Tronco não ficou sigiloso'; end if;

  -- Venerável (tudo) e Tesoureiro: não leem o agradecimento, leem a cobrança
  foreach g in array array[vm, te] loop
    perform set_config('request.jwt.claims', json_build_object('sub', g, 'role', 'authenticated')::text, true);
    set local role authenticated;
    select count(*) into n from public.notificacoes where loja_id = l and mensagem ilike '%Tronco%';
    if n <> 0 then raise exception 'FALHOU: cargo leu o agradecimento do Tronco (%)', n; end if;
    select count(*) into n from public.notificacoes where loja_id = l and tipo = 'cobranca';
    if n <> 1 then raise exception 'FALHOU: cargo deixou de ver a cobrança (%)', n; end if;
    reset role;
  end loop;

  -- o próprio irmão lê o agradecimento
  perform set_config('request.jwt.claims', json_build_object('sub', ir, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into n from public.notificacoes where loja_id = l and mensagem ilike '%Tronco%';
  if n <> 1 then raise exception 'FALHOU: o irmão não lê o próprio agradecimento (%)', n; end if;
  reset role;

  -- auditoria: nada do Tronco com irmão ou com o usuário que informou
  select count(*) into n from public.audit_log
  where loja_id = l and tabela = 'tronco_contribuicoes'
    and (user_id is not null or coalesce(antes, '{}'::jsonb) ? 'irmao_id' or coalesce(depois, '{}'::jsonb) ? 'irmao_id');
  if n <> 0 then raise exception 'FALHOU: auditoria do Tronco guarda quem foi (% linhas)', n; end if;
  select count(*) into n from public.audit_log
  where loja_id = l and tabela = 'tronco_contribuicoes';
  if n = 0 then raise exception 'FALHOU: auditoria do Tronco parou de registrar'; end if;
  select count(*) into n from public.audit_log a
  where a.loja_id = l and a.tabela = 'lancamentos'
    and (coalesce(a.antes, '{}'::jsonb)->>'irmao_id' = i_ir::text or coalesce(a.depois, '{}'::jsonb)->>'irmao_id' = i_ir::text);
  if n <> 0 then raise exception 'FALHOU: auditoria do lançamento do Tronco guarda o irmão (%)', n; end if;

  raise notice 'OK tronco_anonimo_avisos_auditoria';
  raise exception 'ROLLBACK_OK';
end $$;
