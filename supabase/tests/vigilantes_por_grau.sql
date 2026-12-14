-- Quem acompanha cada grau: Venerável troca, irmão comum não; edição direta do cargo segue barrada;
-- pode_avaliar acompanha a troca; trocar_rito volta ao padrão do rito.
do $$
declare u uuid := gen_random_uuid(); u1 uuid := gen_random_uuid(); u2 uuid := gen_random_uuid();
  l uuid; g uuid; i1 uuid; i2 uuid; r text := ''; j jsonb; reaa uuid; york uuid;
begin
  select id into reaa from public.ritos where sigla = 'REAA';
  select id into york from public.ritos where sigla = 'YORK';
  insert into auth.users (id, email, aud, role, email_confirmed_at) values
    (u, 'vm_vg@t.com', 'authenticated', 'authenticated', now()),
    (u1, 'v1_vg@t.com', 'authenticated', 'authenticated', now()),
    (u2, 'v2_vg@t.com', 'authenticated', 'authenticated', now());
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  l := public.criar_loja('Loja Vig', '1', (select id from public.orientes where nome = 'GOB-SP'), reaa, 'X', 'SP', 'Venerável');
  reset role;
  select id into g from public.gestoes where loja_id = l limit 1;
  if g is null then insert into public.gestoes (loja_id, nome, inicio, fim) values (l, 'G', current_date - 1, current_date + 365) returning id into g; end if;
  perform set_config('malhete.sistema', 'on', true);
  insert into public.irmaos (loja_id, nome, grau, situacao, user_id) values (l, 'Irmão Um', 3, 'ativo', u1) returning id into i1;
  insert into public.irmaos (loja_id, nome, grau, situacao, user_id) values (l, 'Irmão Dois', 3, 'ativo', u2) returning id into i2;
  perform set_config('malhete.sistema', 'off', true);
  insert into public.mandatos (loja_id, gestao_id, irmao_id, cargo_id, inicio, fim) values
    (l, g, i1, (select id from public.loja_cargos where loja_id = l and codigo = 'primeiro_vigilante'), current_date, current_date + 365),
    (l, g, i2, (select id from public.loja_cargos where loja_id = l and codigo = 'segundo_vigilante'), current_date, current_date + 365);

  -- padrão: 2º Vig com Aprendizes
  perform set_config('request.jwt.claims', json_build_object('sub', u2, 'role', 'authenticated')::text, true);
  set local role authenticated;
  r := r || format('padrão 2ºVig avalia Ap=%s Cm=%s | ', public.pode_avaliar(l, 1::smallint), public.pode_avaliar(l, 2::smallint));
  begin perform public.definir_vigilancia_graus(l, 'primeiro_vigilante'); r := r || 'ERRO: Vigilante trocou | ';
  exception when others then r := r || 'Vigilante barrado | '; end;
  reset role;

  -- Venerável troca
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.definir_vigilancia_graus(l, 'orador'); r := r || 'ERRO: aceitou orador | ';
  exception when others then r := r || 'orador recusado | '; end;
  j := public.definir_vigilancia_graus(l, 'primeiro_vigilante');
  r := r || 'troca ' || (j->>'mudou') || ' | ';
  -- edição direta continua barrada
  begin
    update public.loja_cargos set grau_acompanhado = 3 where loja_id = l and codigo = 'primeiro_vigilante';
    r := r || 'ERRO: update direto passou | ';
  exception when others then r := r || 'update direto barrado | '; end;
  reset role;

  perform set_config('request.jwt.claims', json_build_object('sub', u1, 'role', 'authenticated')::text, true);
  set local role authenticated;
  r := r || format('1ºVig agora Ap=%s Cm=%s | ', public.pode_avaliar(l, 1::smallint), public.pode_avaliar(l, 2::smallint));
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', u2, 'role', 'authenticated')::text, true);
  set local role authenticated;
  r := r || format('2ºVig agora Ap=%s Cm=%s | ', public.pode_avaliar(l, 1::smallint), public.pode_avaliar(l, 2::smallint));
  reset role;

  -- repetir não muda nem audita de novo
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  j := public.definir_vigilancia_graus(l, 'primeiro_vigilante');
  r := r || 'repetir mudou=' || (j->>'mudou') || ' | ';
  reset role;
  r := r || format('auditoria=%s | ', (select count(*) from public.audit_log where loja_id = l and acao = 'vigilancia_graus'));

  -- troca de rito volta ao padrão do rito
  set local role authenticated;
  perform public.trocar_rito(l, york);
  reset role;
  r := r || format('York: 1ºVig ga=%s 2ºVig ga=%s',
    (select grau_acompanhado from public.loja_cargos where loja_id = l and codigo = 'primeiro_vigilante'),
    (select grau_acompanhado from public.loja_cargos where loja_id = l and codigo = 'segundo_vigilante'));
  raise exception 'RESULTADO: %', r;
end $$;
