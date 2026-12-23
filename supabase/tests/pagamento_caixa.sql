-- De qual caixa sai o pagamento (0157). Loja 998 do TESTE; tudo é desfeito no fim (raise).
do $$
declare
  l uuid; u uuid; cx uuid; bc uuid; tr uuid; cat uuid; aux uuid; tit uuid; n int; r text := ''; s_cx numeric; s_bc numeric; s_tr numeric; v numeric;
begin
  select id into l from public.lojas where numero = '998';
  select i.user_id into u from public.irmaos i join public.mandatos m on m.irmao_id = i.id join public.loja_cargos c on c.id = m.cargo_id
   where i.loja_id = l and c.codigo = 'tesoureiro' and i.user_id is not null limit 1;
  select id into cx from public.contas_financeiras where loja_id = l and tipo = 'caixa';
  select id into bc from public.contas_financeiras where loja_id = l and tipo = 'banco';
  select id into tr from public.contas_financeiras where loja_id = l and tipo = 'tronco';
  select id into cat from public.categorias_financeiras where loja_id = l and codigo = 'beneficencia';
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  select saldo into s_cx from public.contas_saldo where conta_id = cx;
  select saldo into s_bc from public.contas_saldo where conta_id = bc;
  select saldo into s_tr from public.contas_saldo where conta_id = tr;

  insert into public.auxilios (loja_id, beneficiario, valor, motivo) values (l, 'Fictício', 40, 'teste') returning id into aux;
  begin perform public.decidir_auxilio(aux, true); r := r || '1 ERRO | ';
  exception when others then r := r || '1 sem caixa: ' || sqlerrm || ' | '; end;
  perform public.decidir_auxilio(aux, true, cx);
  select count(*) into n from public.auxilios a join public.lancamentos x on x.id = a.lancamento_id where a.id = aux and x.conta_id = cx and x.valor = 40;
  r := r || format('2 auxílio saiu do Caixa=%s/1 | ', n);

  insert into public.titulos (loja_id, natureza, descricao, categoria_id, valor, vencimento) values (l, 'pagar', 'Conta fictícia', cat, 70, current_date) returning id into tit;
  perform public.baixar_titulo(tit, tr, current_date, 30);
  perform public.baixar_titulo(tit, cx, current_date, 40);
  select saldo into v from public.contas_saldo where conta_id = tr; r := r || format('3 Tronco variou %s/-30 | ', v - s_tr);
  select saldo into v from public.contas_saldo where conta_id = cx; r := r || format('4 Caixa variou %s/-80 | ', v - s_cx);
  select saldo into v from public.contas_saldo where conta_id = bc; r := r || format('5 Banco variou %s/0', v - s_bc);
  raise exception 'RESULTADO %', r;
end $$;
