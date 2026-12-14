-- 0137 (05/12): PIX na chave não reconhecido.
-- (a) O Asaas manda "criada" antes de "recebida": a conta automática nasce no 1º aviso e, no 2º (que vem sem o cliente),
--     o reconhecimento pulava o pagamento porque a conta já existia. Tem de dar baixa na conta certa e cancelar a automática.
-- (b) O banco do irmão (Caixa) lê o copia e cola do QR do Tronco mas manda como PIX na chave, sem pixQrCodeId;
--     sobra só a mensagem "Tronco de Beneficencia". Tem de cair na contribuição aguardando (até 8 dias), anônimo.
do $$ declare
  t uuid := gen_random_uuid(); l uuid; cx uuid; ia uuid; ib uuid; tm uuid; c1 uuid; c2 uuid; c3 uuid; st text; n int; r text;
  auto text := 'Cobrança gerada automaticamente a partir de Pix recebido.';
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at) values (t, 'pca@t.com', 'authenticated', 'authenticated', now());
  perform set_config('request.jwt.claims', json_build_object('sub', t, 'role', 'authenticated')::text, true);
  set local role authenticated;
  l := public.criar_loja('L', '1', (select id from public.orientes where nome = 'GOB-SP'), (select id from public.ritos where sigla = 'REAA'), 'X', 'SP', 'T');
  reset role;
  perform set_config('request.jwt.claims', '', true);
  select id into cx from public.contas_financeiras where loja_id = l and tipo = 'banco';
  perform set_config('malhete.sistema', 'on', true);
  insert into public.irmaos (loja_id, nome, grau, cim, data_iniciacao, situacao, cpf) values
    (l, 'Fulano Teste', 3, '1', '2020-01-01', 'ativo', '52998224725') returning id into ia;
  insert into public.irmaos (loja_id, nome, grau, cim, data_iniciacao, situacao, cpf) values
    (l, 'Beltrano Teste', 3, '2', '2020-01-01', 'ativo', '11144477735') returning id into ib;
  insert into public.titulos (loja_id, natureza, descricao, categoria_id, irmao_id, valor, vencimento, competencia, origem)
    values (l, 'receber', 'Mensalidade novembro', (select id from public.categorias_financeiras where loja_id = l and codigo = 'mensalidades'),
            ia, 277, '2026-11-08', '2026-11-08', 'mensalidade') returning id into tm;
  perform set_config('malhete.sistema', 'off', true);
  insert into public.integracoes_asaas (loja_id, ambiente, conta_id, segredo_id, chave_final) values (l, 'sandbox', cx, gen_random_uuid(), 'xxxx');

  -- (a) mensalidade paga digitando a chave: "criada" (com cliente) e depois "recebida" (sem cliente, a conta já existe)
  perform public.asaas_espelhar_pagamento(l, 'PAYMENT_CREATED',
    jsonb_build_object('id', 'pay_A', 'value', 277, 'netValue', 277, 'status', 'PENDING', 'billingType', 'PIX', 'customer', 'cus_A',
      'dueDate', '2026-11-17', 'description', auto),
    jsonb_build_object('id', 'cus_A', 'name', 'Fulano Teste', 'cpfCnpj', '52998224725'));
  r := public.asaas_espelhar_pagamento(l, 'PAYMENT_RECEIVED',
    jsonb_build_object('id', 'pay_A', 'value', 277, 'netValue', 277, 'status', 'RECEIVED', 'billingType', 'PIX', 'customer', 'cus_A',
      'paymentDate', '2026-11-17', 'dueDate', '2026-11-17', 'description', auto), null);
  if (select valor_pago from public.titulos where id = tm) <> 277 then
    raise exception 'FALHOU (a): mensalidade não recebeu baixa (resultado: %)', r; end if;
  select count(*) into n from public.titulos where loja_id = l and not cancelado and descricao ilike 'Cobrança gerada automaticamente%';
  if n <> 0 then raise exception 'FALHOU (a): ficou conta automática do PIX aberta (%)', n; end if;
  -- aviso repetido não lança de novo
  perform public.asaas_espelhar_pagamento(l, 'VARREDURA',
    jsonb_build_object('id', 'pay_A', 'value', 277, 'netValue', 277, 'status', 'RECEIVED', 'billingType', 'PIX', 'customer', 'cus_A',
      'paymentDate', '2026-11-17', 'dueDate', '2026-11-17', 'description', auto), null);
  select count(*) into n from public.lancamentos where loja_id = l and documento = 'pay_A' and estorno_de is null;
  if n <> 1 then raise exception 'FALHOU (a): % lançamentos para o mesmo PIX', n; end if;

  -- (b) Tronco pelo copia e cola, banco sem pixQrCodeId, 4 dias depois do convite, avisos "criada" e "recebida"
  insert into public.tronco_contribuicoes (loja_id, irmao_id, valor, txid, status, origem, informado_em, asaas_qr_id)
    values (l, ib, 100, 'TRONCOMB', 'aguardando', 'pix_chave', '2026-11-28 02:01:12+00', 'QR_MB') returning id into c1;
  perform public.asaas_espelhar_pagamento(l, 'PAYMENT_CREATED',
    jsonb_build_object('id', 'pay_B', 'value', 100, 'netValue', 100, 'status', 'PENDING', 'billingType', 'PIX', 'customer', 'cus_B',
      'dueDate', '2026-12-01', 'description', auto || ' Mensagem: Tronco de Beneficencia'),
    jsonb_build_object('id', 'cus_B', 'name', 'BELTRANO TESTE', 'cpfCnpj', '11144477735'));
  r := public.asaas_espelhar_pagamento(l, 'PAYMENT_RECEIVED',
    jsonb_build_object('id', 'pay_B', 'value', 100, 'netValue', 100, 'status', 'RECEIVED', 'billingType', 'PIX', 'customer', 'cus_B',
      'paymentDate', '2026-12-01', 'dueDate', '2026-12-01', 'description', auto || ' Mensagem: Tronco de Beneficencia'), null);
  select status into st from public.tronco_contribuicoes where id = c1;
  if st <> 'confirmada' then raise exception 'FALHOU (b): Tronco pela mensagem não confirmou (status %, resultado %)', st, r; end if;
  select count(*) into n from public.titulos where loja_id = l and not cancelado and descricao ilike 'Cobrança gerada automaticamente%';
  if n <> 0 then raise exception 'FALHOU (b): ficou conta automática do Tronco (%)', n; end if;
  select count(*) into n from public.lancamentos x join public.categorias_financeiras k on k.id = x.categoria_id
    where x.loja_id = l and x.documento = 'pay_B' and k.codigo = 'tronco' and x.irmao_id is null and x.estorno_de is null;
  if n <> 1 then raise exception 'FALHOU (b): Tronco não lançado uma vez e anônimo (%)', n; end if;

  -- (c) Tronco pela mensagem vindo de conta de outra pessoa (não reconhecida): uma só contribuição com esse valor
  insert into public.tronco_contribuicoes (loja_id, irmao_id, valor, txid, status, origem, informado_em, asaas_qr_id)
    values (l, ia, 70, 'TRONCOC', 'aguardando', 'pix_chave', '2026-11-30 23:00:00+00', 'QR_C') returning id into c2;
  r := public.asaas_espelhar_pagamento(l, 'PAYMENT_RECEIVED',
    jsonb_build_object('id', 'pay_C', 'value', 70, 'netValue', 70, 'status', 'RECEIVED', 'billingType', 'PIX', 'customer', 'cus_C',
      'paymentDate', '2026-12-02', 'dueDate', '2026-12-02', 'description', auto || ' Mensagem: Tronco de Beneficencia'),
    jsonb_build_object('id', 'cus_C', 'name', 'Esposa Do Fulano', 'cpfCnpj', '39053344705'));
  select status into st from public.tronco_contribuicoes where id = c2;
  if st <> 'confirmada' then raise exception 'FALHOU (c): Tronco de outra conta não confirmou (status %, resultado %)', st, r; end if;

  -- (d) ambíguo: duas contribuições de 50 de irmãos diferentes e pagador desconhecido: nada vira Tronco sozinho
  insert into public.tronco_contribuicoes (loja_id, irmao_id, valor, txid, status, origem, informado_em, asaas_qr_id)
    values (l, ia, 50, 'TRONCOD1', 'aguardando', 'pix_chave', '2026-12-01 23:00:00+00', 'QR_D1') returning id into c2;
  insert into public.tronco_contribuicoes (loja_id, irmao_id, valor, txid, status, origem, informado_em, asaas_qr_id)
    values (l, ib, 50, 'TRONCOD2', 'aguardando', 'pix_chave', '2026-12-01 23:00:00+00', 'QR_D2') returning id into c3;
  perform public.asaas_espelhar_pagamento(l, 'PAYMENT_RECEIVED',
    jsonb_build_object('id', 'pay_D', 'value', 50, 'netValue', 50, 'status', 'RECEIVED', 'billingType', 'PIX', 'customer', 'cus_D',
      'paymentDate', '2026-12-02', 'dueDate', '2026-12-02', 'description', auto || ' Mensagem: Tronco de Beneficencia'),
    jsonb_build_object('id', 'cus_D', 'name', 'Desconhecido', 'cpfCnpj', '71428793860'));
  select count(*) into n from public.tronco_contribuicoes where id in (c2, c3) and status = 'confirmada';
  if n <> 0 then raise exception 'FALHOU (d): contribuição ambígua confirmada sozinha'; end if;

  -- (e) contribuição de 10 dias antes não é pega pela mensagem
  insert into public.tronco_contribuicoes (loja_id, irmao_id, valor, txid, status, origem, informado_em, asaas_qr_id)
    values (l, ib, 40, 'TRONCOE', 'aguardando', 'pix_chave', '2026-11-22 23:00:00+00', 'QR_E') returning id into c3;
  perform public.asaas_espelhar_pagamento(l, 'PAYMENT_RECEIVED',
    jsonb_build_object('id', 'pay_E', 'value', 40, 'netValue', 40, 'status', 'RECEIVED', 'billingType', 'PIX', 'customer', 'cus_B',
      'paymentDate', '2026-12-02', 'dueDate', '2026-12-02', 'description', auto || ' Mensagem: Tronco de Beneficencia'),
    jsonb_build_object('id', 'cus_B', 'name', 'BELTRANO TESTE', 'cpfCnpj', '11144477735'));
  select status into st from public.tronco_contribuicoes where id = c3;
  if st <> 'aguardando' then raise exception 'FALHOU (e): contribuição de 10 dias antes virou Tronco'; end if;

  raise notice 'OK pix_chave_aviso_criada_antes';
  raise exception 'ROLLBACK_OK';
end $$;
