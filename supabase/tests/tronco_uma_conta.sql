-- Saldo do Tronco numa conta só (0158). Loja 998 do TESTE; tudo é desfeito no fim (raise).
do $$
declare
  l uuid; u uuid; tr uuid; bc uuid; kt uuid; kb uuid; ko uuid; km uuid; x uuid; g uuid; irm uuid; r text := ''; j jsonb;
begin
  select id into l from public.lojas where numero = '998';
  select i.user_id, m.gestao_id into u, g from public.irmaos i join public.mandatos m on m.irmao_id = i.id join public.loja_cargos c on c.id = m.cargo_id
   where i.loja_id = l and c.codigo = 'tesoureiro' and i.user_id is not null limit 1;
  select id into tr from public.contas_financeiras where loja_id = l and tipo = 'tronco';
  select id into bc from public.contas_financeiras where loja_id = l and tipo = 'banco';
  select id into kt from public.categorias_financeiras where loja_id = l and codigo = 'tronco';
  select id into kb from public.categorias_financeiras where loja_id = l and codigo = 'beneficencia';
  select k.id into ko from public.categorias_financeiras k where k.loja_id = l and k.tipo = 'despesa' and k.codigo is distinct from 'beneficencia' limit 1;
  select k.id into km from public.categorias_financeiras k where k.loja_id = l and k.tipo = 'receita' and k.codigo is distinct from 'tronco' limit 1;
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  r := r || format('0 vazio=%s/0 | ', public.tronco_saldo(l)->>'saldo');
  update public.contas_financeiras set saldo_inicial = 500 where id = tr;
  r := r || format('1 inicial=%s/500 | ', public.tronco_saldo(l)->>'saldo');
  insert into public.lancamentos (loja_id, conta_id, categoria_id, tipo, valor, data, descricao) values
    (l, tr, kt, 'receita', 100, current_date, 'Saco'), (l, bc, kt, 'receita', 50, current_date, 'PIX de Fulano');
  r := r || format('2 saco e PIX=%s/650 | ', public.tronco_saldo(l)->>'saldo');
  insert into public.lancamentos (loja_id, conta_id, categoria_id, tipo, valor, data, descricao) values (l, bc, kb, 'despesa', 30, current_date, 'Pix para Beltrano');
  insert into public.lancamentos (loja_id, conta_id, categoria_id, tipo, valor, data, descricao) values (l, tr, ko, 'despesa', 20, current_date, 'Outra') returning id into x;
  r := r || format('3 auxílio e outra despesa=%s/600 | ', public.tronco_saldo(l)->>'saldo');
  insert into public.lancamentos (loja_id, conta_id, conta_destino_id, tipo, valor, data, descricao) values (l, tr, bc, 'transferencia', 70, current_date, 'Depósito do saco');
  insert into public.lancamentos (loja_id, conta_id, categoria_id, tipo, valor, data, descricao) values
    (l, bc, km, 'receita', 999, current_date, 'Mensalidade'), (l, bc, ko, 'despesa', 111, current_date, 'Luz');
  r := r || format('4 transferência e caixa da Loja não mudam=%s/600 | ', public.tronco_saldo(l)->>'saldo');
  perform public.excluir_lancamento(x, 'digitado por engano');
  j := public.tronco_saldo(l);
  r := r || format('5 despesa excluída volta=%s/620, movimentos=%s/3, nome vazou=%s/f | ', j->>'saldo', jsonb_array_length(j->'movimentos'), (j->'movimentos')::text ~ 'Fulano|Beltrano');
  r := r || format('6 fecha=%s/t | ', (j->>'inicial')::numeric + (j->>'entradas')::numeric - (j->>'auxilios')::numeric - (j->>'outras')::numeric = (j->>'saldo')::numeric);
  -- Hospitaleiro (tronco.ler) vê o mesmo número; irmão sem cargo e quem é de fora não veem
  select m.irmao_id into irm from public.mandatos m join public.loja_cargos c on c.id = m.cargo_id
   where m.loja_id = l and c.codigo = 'hospitaleiro' and current_date between m.inicio and m.fim limit 1;
  insert into auth.users (id, email, aud, role, email_confirmed_at) values ('00000000-0000-4000-8000-000000000158', 'hosp158@t.com', 'authenticated', 'authenticated', now());
  perform set_config('malhete.sistema', 'on', true);
  update public.irmaos set user_id = '00000000-0000-4000-8000-000000000158' where id = irm;
  perform set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000158","role":"authenticated"}', true);
  r := r || format('7 Hospitaleiro vê=%s/620 | ', public.tronco_saldo(l)->>'saldo');
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
  r := r || format('8 sem cargo vê=%s/nada', coalesce(public.tronco_saldo(l)::text, 'nada'));
  raise exception 'RESULTADO %', r;
end $$;
