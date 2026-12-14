-- Rito Moderno pelo ritual oficial (0142): cobridores com os códigos comuns, 3º Experto, sem Diáconos;
-- o cobridor continua o mesmo cargo ao trocar REAA <-> Moderno.
do $$
declare u uuid := gen_random_uuid(); l uuid; c uuid; r text;
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at) values (u, 'vm_mod@t.com', 'authenticated', 'authenticated', now());
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  l := public.criar_loja('Loja Moderna', '1', (select id from public.orientes where nome = 'GOB-SP'), (select id from public.ritos where sigla = 'MODERNO'), 'X', 'SP', 'Venerável');
  reset role;
  select id into c from public.loja_cargos where loja_id = l and codigo = 'cobridor_interno';
  r := format('cargos: %s | sem guarda=%s | sem diácono=%s | ',
    (select string_agg(nome, ', ' order by ordem) from public.loja_cargos where loja_id = l and ordem < 30),
    not exists (select 1 from public.loja_cargos where loja_id = l and codigo like 'guarda%'),
    not exists (select 1 from public.loja_cargos where loja_id = l and codigo like '%diacono'));
  set local role authenticated;
  perform public.trocar_rito(l, (select id from public.ritos where sigla = 'REAA'));
  r := r || 'no REAA=' || (select nome from public.loja_cargos where id = c);
  perform public.trocar_rito(l, (select id from public.ritos where sigla = 'MODERNO'));
  reset role;
  r := r || ' | de volta=' || (select nome from public.loja_cargos where id = c);
  raise exception 'RESULTADO: %', r;
end $$;
