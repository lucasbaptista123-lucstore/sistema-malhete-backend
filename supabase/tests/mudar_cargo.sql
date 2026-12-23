-- Troca de cargo de quem já ocupa outro (0156). Loja 998 do TESTE; tudo é desfeito no fim (raise).
do $$
declare
  l uuid; u uuid; g uuid; g_i date; g_f date; a uuid; b uuid; c uuid; sec uuid; ora uuid; hos uuid; tes uuid;
  hoje date := current_date; m uuid; n int; r text := '';
begin
  select id into l from public.lojas where numero = '998';
  select user_id into u from public.irmaos where loja_id = l and user_id is not null limit 1;
  select id, inicio, fim into g, g_i, g_f from public.gestoes where loja_id = l limit 1;
  select id into a from public.irmaos where loja_id = l and nome like 'Ademar%';
  select id into b from public.irmaos where loja_id = l and nome like 'Benício%';
  select id into c from public.irmaos where loja_id = l and nome like 'Caetano%';
  select id into sec from public.loja_cargos where loja_id = l and codigo = 'secretario';
  select id into ora from public.loja_cargos where loja_id = l and codigo = 'orador';
  select id into hos from public.loja_cargos where loja_id = l and codigo = 'hospitaleiro';
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  perform set_config('malhete.sistema', 'on', true);
  delete from public.mandatos where loja_id = l and cargo_id in (sec, ora, hos);
  perform set_config('malhete.sistema', 'off', true);
  insert into public.mandatos (loja_id, gestao_id, irmao_id, cargo_id, inicio, fim) values (l, g, a, sec, g_i, g_f), (l, g, b, ora, g_i, g_f);
  -- envelhece: cargos já exercidos (travados)
  perform set_config('malhete.sistema', 'on', true);
  update public.mandatos set criado_em = now() - interval '60 days' where cargo_id in (sec, ora);
  perform set_config('malhete.sistema', 'off', true);

  begin perform public.mudar_cargo(g, ora, a, hoje, 'teste de troca', 'acumular'); r := r || '1 ERRO | ';
  exception when others then r := r || '1 acumular recusa ok | '; end;

  -- dois irmãos trocam
  perform public.mudar_cargo(g, ora, a, hoje, 'teste de troca', 'trocar');
  select count(*) into n from public.mandatos where (irmao_id, cargo_id, inicio, fim) in ((a, sec, g_i, hoje - 1), (b, ora, g_i, hoje - 1), (a, ora, hoje, g_f), (b, sec, hoje, g_f));
  r := r || format('2 trocar e histórico=%s/4 | ', n);

  -- deixa o antigo e vai para cargo vago
  perform public.mudar_cargo(g, hos, a, hoje + 10, 'teste de troca', 'deixar');
  select count(*) into n from public.mandatos where (irmao_id, cargo_id, inicio, fim) in ((a, ora, hoje, hoje + 9), (a, hos, hoje + 10, g_f));
  r := r || format('3 deixar=%s/2 | ', n);

  -- sem dizer nada, assume um e sai do outro
  perform public.mudar_cargo(g, ora, b, hoje + 10, 'teste de troca');
  select count(*) into n from public.mandatos where (irmao_id, cargo_id, inicio, fim) in ((b, sec, hoje, hoje + 9), (b, ora, hoje + 10, g_f));
  r := r || format('4 sai do outro=%s/2 | ', n);
  select count(*) into n from (select irmao_id from public.mandatos where loja_id = l and hoje + 20 between inicio and fim group by 1 having count(*) > 1) x;
  r := r || format('5 com dois cargos=%s/0 | ', n);
  perform public.alterar_situacao(b, 'irregular', 'inadimplencia', hoje + 15);

  -- quem está no cargo sai para um irmão livre; repetir é recusado
  perform public.mudar_cargo(g, hos, c, hoje + 20, 'teste de troca');
  begin perform public.mudar_cargo(g, hos, c, hoje + 21, 'teste de troca'); r := r || '6 ERRO | ';
  exception when others then r := r || '6 repetido recusa ok | '; end;
  begin insert into public.mandatos (loja_id, gestao_id, irmao_id, cargo_id, inicio, fim) values (l, g, c, ora, hoje + 25, g_f); r := r || '7 ERRO | ';
  exception when others then r := r || '7 segundo cargo direto recusa ok | '; end;
  begin perform public.mudar_cargo(g, sec, a, g_f + 1, 'teste de troca', 'deixar'); r := r || '8 ERRO | ';
  exception when others then r := r || '8 fora da gestão recusa ok | '; end;
  select count(*) into n from public.audit_log where loja_id = l and acao = 'mudanca_cargo' and em > now() - interval '1 minute';
  r := r || format('9 auditoria=%s/4 | ', n);

  -- quem não tem permissão
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
  begin perform public.mudar_cargo(g, sec, c, hoje, 'teste de troca', 'deixar'); r := r || '10 ERRO';
  exception when others then r := r || '10 sem permissão recusa ok'; end;
  raise exception 'RESULTADO %', r;
end $$;
