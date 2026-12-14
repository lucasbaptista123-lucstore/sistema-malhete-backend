-- Rito de York pelo ritual oficial (0143): Mestre de Harmonia, Mestre de Banquetes, Mestre de Caridade, Venerável Imediato;
-- o Guarda Interno continua o mesmo cargo ao trocar REAA <-> York.
do $$
declare u uuid := gen_random_uuid(); l uuid; c uuid; r text;
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at) values (u, 'vm_york@t.com', 'authenticated', 'authenticated', now());
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  l := public.criar_loja('Loja York', '1', (select id from public.orientes where nome = 'GOB-SP'), (select id from public.ritos where sigla = 'YORK'), 'X', 'SP', 'Venerável');
  reset role;
  select id into c from public.loja_cargos where loja_id = l and codigo = 'cobridor_interno';
  r := format('cargos: %s | sem organista=%s | sem mordomo=%s | ',
    (select string_agg(nome, ', ' order by ordem) from public.loja_cargos where loja_id = l and ordem < 30),
    not exists (select 1 from public.loja_cargos where loja_id = l and codigo = 'organista'),
    not exists (select 1 from public.loja_cargos where loja_id = l and codigo = 'mordomo'));
  set local role authenticated;
  perform public.trocar_rito(l, (select id from public.ritos where sigla = 'REAA'));
  r := r || 'no REAA=' || (select nome from public.loja_cargos where id = c);
  perform public.trocar_rito(l, (select id from public.ritos where sigla = 'YORK'));
  reset role;
  r := r || ' | de volta=' || (select nome from public.loja_cargos where id = c);
  raise exception 'RESULTADO: %', r;
end $$;
