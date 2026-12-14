-- 0151: o aviso de débitos lista e cobra só o vencido e o que vence até o fim do mês; o mês seguinte fica de fora.
do $$ declare u uuid := gen_random_uuid(); l uuid; i uuid; cat uuid; n public.notificacoes; r text := '';
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at) values (u, 'adm@t.com', 'authenticated', 'authenticated', now());
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  l := public.criar_loja('L', '1', (select id from public.orientes where nome = 'GOB-SP'), (select id from public.ritos where sigla = 'REAA'), 'X', 'SP', 'T');
  reset role;
  select id into cat from public.categorias_financeiras where loja_id = l and codigo = 'mensalidades';
  insert into public.tesouraria_config (loja_id, pix_chave) values (l, 'loja@pix.com') on conflict (loja_id) do update set pix_chave = 'loja@pix.com';
  perform set_config('malhete.sistema', 'on', true);
  insert into public.irmaos (loja_id, nome, grau, cim, data_iniciacao, situacao, telefone) values (l, 'Fulano Teste', 3, '1', '2020-01-01', 'ativo', '11999990001') returning id into i;
  insert into public.titulos (loja_id, natureza, descricao, categoria_id, irmao_id, valor, vencimento, competencia, origem) values
    (l, 'receber', 'Atrasada', cat, i, 100, private.hoje_sp() - 20, private.hoje_sp() - 20, 'manual'),
    (l, 'receber', 'Deste mês', cat, i, 100, (date_trunc('month', private.hoje_sp()) + interval '1 month - 1 day')::date, private.hoje_sp(), 'manual'),
    (l, 'receber', 'Mês que vem', cat, i, 100, (date_trunc('month', private.hoje_sp()) + interval '1 month 6 days')::date, private.hoje_sp(), 'manual');
  perform set_config('malhete.sistema', 'off', true);
  set local role authenticated;
  perform public.avisar_mensalidades(l, array[i], 'Ir∴ {nome}, em aberto {valor}.');
  reset role;
  select * into n from public.notificacoes where loja_id = l and tipo = 'debito';
  r := n.mensagem || ' || títulos no botão: ' || (select count(*) from public.titulos where id = any (n.titulos))
       || ' || mês que vem no aviso: ' || (n.mensagem like '%Mês que vem%');
  raise exception 'RESULTADO: %', r;
end $$;
