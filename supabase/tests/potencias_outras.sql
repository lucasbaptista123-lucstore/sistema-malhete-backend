-- 0152: Loja de qualquer Potência. Fora do GOB exige o nome da Potência; documentos usam esse nome; GOB continua igual.
do $$ declare u uuid := gen_random_uuid(); l1 uuid; l2 uuid; r text := ''; ok boolean;
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at) values (u, 'adm@t.com', 'authenticated', 'authenticated', now());
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  -- Grande Loja sem nome: recusa
  begin
    perform public.criar_loja('L', '1', (select id from public.orientes where nome = 'CMSB-MG'), (select id from public.ritos where sigla = 'REAA'), 'BH', 'SP', 'T');
    r := r || 'sem nome ACEITOU | ';
  exception when others then r := r || 'sem nome: ' || sqlerrm || ' | ';
  end;
  l1 := public.criar_loja('L', '1', (select id from public.orientes where nome = 'CMSB-MG'), (select id from public.ritos where sigla = 'REAA'), 'BH', 'SP', 'T',
                          3::smallint, null, '  Grande Loja Maçônica de Minas Gerais ');
  l2 := public.criar_loja('M', '2', (select id from public.orientes where nome = 'GOB-SP'), (select id from public.ritos where sigla = 'REAA'), 'SJC', 'SP', 'T');
  -- apagar o nome de uma Loja fora do GOB: recusa
  begin
    update public.lojas set potencia_nome = '' where id = l1;
    r := r || 'apagar ACEITOU | ';
  exception when others then r := r || 'apagar: ' || sqlerrm || ' | ';
  end;
  reset role;
  r := r || 'uf=' || (select uf from public.lojas where id = l1)
       || ' | oficio CMSB=' || private.dados_oficio(l1)::text
       || ' | oficio GOB=' || private.dados_oficio(l2)::text
       || ' | painel=' || (select nome from public.lojas where id = l1) ;
  raise exception 'RESULTADO: %', r;
end $$;
