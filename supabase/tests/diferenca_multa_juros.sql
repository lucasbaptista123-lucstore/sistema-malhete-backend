-- 0148 (13/12): irmão paga atrasado só o valor original pelo PIX avulso. Baixa pelo que veio, a multa e os juros viram
-- conta nova com aviso de divergência; carência; diferença sem encargos; Loja que desliga; QR feito antes de vencer.
-- Multa 10% e juros 10% a.m. (os da Orvalho). Mensalidade 250 vencida em 07/11, paga em 20/11 (13 dias):
-- 25,00 + 250 x 10% / 30 x 13 = 10,83, diferença 35,83.
do $$ declare
  u uuid := gen_random_uuid(); l uuid; cx uuid; cat uuid; ia uuid; ib uuid; ic uuid; id_ uuid;
  t1 uuid; t2 uuid; t3 uuid; t4 uuid; t5 uuid; t6 uuid; t7 uuid; d uuid; r text := ''; x text; n int; v numeric; j jsonb;
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at) values (u, 'dif@t.com', 'authenticated', 'authenticated', now());
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  l := public.criar_loja('L', '1', (select id from public.orientes where nome = 'GOB-SP'), (select id from public.ritos where sigla = 'REAA'), 'X', 'SP', 'T');
  reset role;
  perform set_config('request.jwt.claims', '', true);
  select id into cx from public.contas_financeiras where loja_id = l and tipo = 'banco';
  select id into cat from public.categorias_financeiras where loja_id = l and codigo = 'mensalidades';
  insert into public.tesouraria_config (loja_id, pix_chave, multa_percentual, juros_mensal)
    values (l, 'loja@pix.com', 10, 10)
    on conflict (loja_id) do update set pix_chave = excluded.pix_chave, multa_percentual = 10, juros_mensal = 10;
  perform set_config('malhete.sistema', 'on', true);
  insert into public.irmaos (loja_id, nome, grau, cim, data_iniciacao, situacao, cpf, telefone) values
    (l, 'Fulano Teste', 3, '1', '2020-01-01', 'ativo', '52998224725', '11999990001') returning id into ia;
  insert into public.irmaos (loja_id, nome, grau, cim, data_iniciacao, situacao, cpf) values
    (l, 'Beltrano Teste', 3, '2', '2020-01-01', 'ativo', '11144477735') returning id into ib;
  insert into public.irmaos (loja_id, nome, grau, cim, data_iniciacao, situacao, cpf) values
    (l, 'Ciclano Teste', 3, '3', '2020-01-01', 'ativo', '39053344705') returning id into ic;
  insert into public.irmaos (loja_id, nome, grau, cim, data_iniciacao, situacao, cpf) values
    (l, 'Deltrano Teste', 3, '4', '2020-01-01', 'ativo', '24843803480') returning id into id_;
  insert into public.titulos (loja_id, natureza, descricao, categoria_id, irmao_id, valor, vencimento, competencia, origem)
    values (l, 'receber', 'Mensalidade novembro/2026', cat, ia, 250, '2026-11-07', '2026-11-01', 'mensalidade') returning id into t1;
  insert into public.titulos (loja_id, natureza, descricao, categoria_id, irmao_id, valor, vencimento, competencia, origem)
    values (l, 'receber', 'Mensalidade outubro/2026', cat, ib, 100, '2026-10-07', '2026-10-01', 'mensalidade') returning id into t2;
  insert into public.titulos (loja_id, natureza, descricao, categoria_id, irmao_id, valor, vencimento, competencia, origem)
    values (l, 'receber', 'Mensalidade novembro/2026', cat, ib, 100, '2026-11-07', '2026-11-01', 'mensalidade') returning id into t3;
  insert into public.titulos (loja_id, natureza, descricao, categoria_id, irmao_id, valor, vencimento, competencia, origem)
    values (l, 'receber', 'Mensalidade novembro/2026', cat, ic, 250, '2026-11-07', '2026-11-01', 'mensalidade') returning id into t4;
  insert into public.titulos (loja_id, natureza, descricao, categoria_id, irmao_id, valor, vencimento, competencia, origem)
    values (l, 'receber', 'Mensalidade novembro/2026', cat, id_, 250, '2026-11-07', '2026-11-01', 'mensalidade') returning id into t5;
  perform set_config('malhete.sistema', 'off', true);
  insert into public.integracoes_asaas (loja_id, ambiente, conta_id, segredo_id, chave_final, criado_em) values (l, 'sandbox', cx, gen_random_uuid(), 'xxxx', '2026-01-01');

  -- conta dos encargos: carência
  r := r || 'encargos 13 dias ' || private.encargos_em(l, 250, '2026-11-07', '2026-11-20') || ' | ';
  update public.tesouraria_config set carencia_dias = 5 where loja_id = l;
  r := r || 'carência 5, 3 dias ' || private.encargos_em(l, 250, '2026-11-07', '2026-11-10')
         || ', 5 dias ' || private.encargos_em(l, 250, '2026-11-07', '2026-11-12')
         || ', 6 dias ' || private.encargos_em(l, 250, '2026-11-07', '2026-11-13') || ' | ';
  r := r || 'sem encargos ' || private.encargos_em(l, 250, '2026-11-07', '2026-11-20', true) || ' | ';

  -- (a) PIX avulso de 250 em 20/11: baixa de 250, diferença 35,83, aviso com botões, nenhum "recebemos" solto
  x := public.asaas_espelhar_pagamento(l, 'PAYMENT_RECEIVED',
    jsonb_build_object('id', 'pay_a', 'value', 250, 'netValue', 250, 'status', 'RECEIVED', 'billingType', 'PIX',
      'customer', 'cus_a', 'paymentDate', '2026-11-20'),
    jsonb_build_object('id', 'cus_a', 'name', 'Fulano Teste', 'cpfCnpj', '52998224725'));
  r := r || '(a) ' || x || ' | pago ' || (select valor_pago from public.titulos where id = t1);
  select id into d from public.titulos where diferenca_de = array[t1];
  r := r || ' | dif ' || coalesce((select descricao || ' ' || valor || ' venc+' || (vencimento - private.hoje_sp()) || ' sem_enc ' || sem_encargos
                                    from public.titulos where id = d), 'NENHUMA');
  r := r || ' | aviso ' || coalesce((select (mensagem like 'Ir∴ Fulano, recebemos o seu PIX de R$ 250,00 referente a Mensalidade novembro/2026, vencida em 07/11.%'
                                              and mensagem like '%diferença de R$ 35,83%' and mensagem like '%com vencimento em %. Toque no botão abaixo para pagar a diferença. Em caso de dúvida, fale com a Tesouraria.')::text
                                             || ' botões ' || coalesce(array_length(botoes, 1), 0)
                                      from public.notificacoes where referencia = d and tipo = 'cobranca'), 'NENHUM');
  r := r || ' | baixa solta ' || (select count(*) from public.notificacoes where loja_id = l and irmao_id = ia and tipo = 'baixa');
  x := public.asaas_espelhar_pagamento(l, 'VARREDURA',
    jsonb_build_object('id', 'pay_a', 'value', 250, 'netValue', 250, 'status', 'RECEIVED', 'billingType', 'PIX',
      'customer', 'cus_a', 'paymentDate', '2026-11-20'), null);
  r := r || ' | repetido ' || (select count(*) from public.titulos where irmao_id = ia and diferenca_de is not null) || ' dif | ';

  -- (b) soma de duas contas sem os encargos (100 + 100 = 200 em 20/11): carência 5 já passou nas duas
  x := public.asaas_espelhar_pagamento(l, 'PAYMENT_RECEIVED',
    jsonb_build_object('id', 'pay_b', 'value', 200, 'netValue', 200, 'status', 'RECEIVED', 'billingType', 'PIX',
      'customer', 'cus_b', 'paymentDate', '2026-11-20'),
    jsonb_build_object('id', 'cus_b', 'name', 'Beltrano Teste', 'cpfCnpj', '11144477735'));
  r := r || '(b) ' || x || ' | dif ' || coalesce((select valor::text || ' de ' || array_length(diferenca_de, 1) from public.titulos
                                                 where irmao_id = ib and diferenca_de is not null), 'NENHUMA') || ' | ';

  -- (c) dentro da carência (paga em 11/11, 4 dias): fluxo normal, sem diferença
  x := public.asaas_espelhar_pagamento(l, 'PAYMENT_RECEIVED',
    jsonb_build_object('id', 'pay_c', 'value', 250, 'netValue', 250, 'status', 'RECEIVED', 'billingType', 'PIX',
      'customer', 'cus_c', 'paymentDate', '2026-11-11'),
    jsonb_build_object('id', 'cus_c', 'name', 'Ciclano Teste', 'cpfCnpj', '39053344705'));
  r := r || '(c) pago ' || (select valor_pago from public.titulos where id = t4)
         || ' dif ' || (select count(*) from public.titulos where irmao_id = ic and diferenca_de is not null) || ' | ';

  -- (d) diferença sem encargos, prazo 3, e Loja que desliga
  update public.tesouraria_config set diferenca_com_encargos = false, diferenca_prazo_dias = 3, carencia_dias = 0 where loja_id = l;
  x := public.asaas_espelhar_pagamento(l, 'PAYMENT_RECEIVED',
    jsonb_build_object('id', 'pay_d', 'value', 250, 'netValue', 250, 'status', 'RECEIVED', 'billingType', 'PIX',
      'customer', 'cus_d', 'paymentDate', '2026-11-20'),
    jsonb_build_object('id', 'cus_d', 'name', 'Deltrano Teste', 'cpfCnpj', '24843803480'));
  select id into d from public.titulos where diferenca_de = array[t5];
  r := r || '(d) dif ' || coalesce((select valor || ' venc+' || (vencimento - private.hoje_sp()) || ' sem_enc ' || sem_encargos
                                     || ' enc depois de 40 dias ' || private.encargos_em(l, valor, vencimento, vencimento + 40, sem_encargos)
                                     from public.titulos where id = d), 'NENHUMA');
  r := r || ' pendências ' || (select total from private.pendencias_irmao(id_)) || ' | ';

  update public.tesouraria_config set diferenca_cobrar = false where loja_id = l;
  perform set_config('malhete.sistema', 'on', true);
  insert into public.titulos (loja_id, natureza, descricao, categoria_id, irmao_id, valor, vencimento, competencia, origem)
    values (l, 'receber', 'Mensalidade dezembro/2026', cat, ia, 250, '2026-11-01', '2026-12-01', 'mensalidade') returning id into t6;
  perform set_config('malhete.sistema', 'off', true);
  x := public.asaas_espelhar_pagamento(l, 'PAYMENT_RECEIVED',
    jsonb_build_object('id', 'pay_e', 'value', 250, 'netValue', 250, 'status', 'RECEIVED', 'billingType', 'PIX',
      'customer', 'cus_a', 'paymentDate', '2026-11-20'),
    jsonb_build_object('id', 'cus_a', 'name', 'Fulano Teste', 'cpfCnpj', '52998224725'));
  r := r || '(e) desligado pago ' || (select valor_pago from public.titulos where id = t6)
         || ' dif ' || (select count(*) from public.titulos where diferenca_de = array[t6]) || ' | ';

  -- (f) QR feito antes de vencer (250, sem encargos) e pago em 20/11
  update public.tesouraria_config set diferenca_cobrar = true, diferenca_com_encargos = true, diferenca_prazo_dias = 5 where loja_id = l;
  perform set_config('malhete.sistema', 'on', true);
  insert into public.titulos (loja_id, natureza, descricao, categoria_id, irmao_id, valor, vencimento, competencia, origem)
    values (l, 'receber', 'Mensalidade novembro/2026 (2)', cat, ic, 250, '2026-11-07', '2026-12-01', 'mensalidade') returning id into t7;
  perform set_config('malhete.sistema', 'off', true);
  insert into public.pix_qr (id, loja_id, partes, valor, payload, expira_em)
    values ('QR_F', l, jsonb_build_array(jsonb_build_object('titulo', t7, 'valor', 250)), 250, 'payload', now() + interval '1 day');
  x := public.asaas_espelhar_pagamento(l, 'PAYMENT_RECEIVED',
    jsonb_build_object('id', 'pay_f', 'value', 250, 'netValue', 250, 'status', 'RECEIVED', 'billingType', 'PIX',
      'pixQrCodeId', 'QR_F', 'paymentDate', '2026-11-20'), null);
  r := r || '(f) ' || x || ' dif ' || coalesce((select valor::text from public.titulos where diferenca_de = array[t7]), 'NENHUMA') || ' | ';

  -- (g) validade do QR: em dia com carência 2 vale até o vencimento + 2; em atraso, 7 dias
  update public.tesouraria_config set carencia_dias = 2 where loja_id = l;
  perform set_config('malhete.sistema', 'on', true);
  insert into public.titulos (loja_id, natureza, descricao, categoria_id, irmao_id, valor, vencimento, competencia, origem)
    values (l, 'receber', 'Mensalidade dezembro/2026', cat, ib, 250, private.hoje_sp() + 1, private.hoje_sp(), 'mensalidade') returning id into t6;
  perform set_config('malhete.sistema', 'off', true);
  j := public.pix_qr_titulos_dados(l, array[t6]);
  r := r || '(g) em dia vale +' || ((j->>'valido_ate')::date - private.hoje_sp());
  j := public.pix_qr_titulos_dados(l, array[(select id from public.titulos where diferenca_de = array[t7])]);
  r := r || ', diferença em dia vale +' || ((j->>'valido_ate')::date - private.hoje_sp());
  perform set_config('malhete.sistema', 'on', true);
  update public.titulos set vencimento = private.hoje_sp() - 10 where id = t6;
  perform set_config('malhete.sistema', 'off', true);
  j := public.pix_qr_titulos_dados(l, array[t6]);
  r := r || ', atrasada vale +' || ((j->>'valido_ate')::date - private.hoje_sp()) || ' total ' || (j->>'total');

  raise exception 'RESULTADO: %', r;
end $$;
