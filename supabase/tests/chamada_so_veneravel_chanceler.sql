-- 0136: chamada e encerramento só do Chanceler ou do Venerável; o Vigilante só agenda e edita sessão de estudos
-- ONLINE, não grava presença nem encerra; o aviso de sessão aberta não vai ao Vigilante. TESTE, desfaz tudo (ROLLBACK_OK).
do $$
declare
  v_loja uuid := 'c0e1f241-b32c-4cde-8c09-1dcec02e5d18';
  v_vig uuid := 'dc938b7b-428f-47db-8e96-9f3136714152';   -- 2º Vigilante (sessoes.estudos)
  v_vig_irmao uuid; v_s uuid; v_a record; v_b record; v_alvo uuid; ok_ boolean; n int;
begin
  select id into v_vig_irmao from irmaos where user_id = v_vig and loja_id = v_loja;
  insert into sessoes (loja_id, tipo, grau, data, hora, status, modalidade, link_online)
    values (v_loja, 'estudos', 1, current_date - 1, '20:00', 'agendada', 'online', 'https://meet.google.com/teste') returning id into v_s;
  select id into v_alvo from irmaos where loja_id = v_loja and situacao = 'ativo' and id <> v_vig_irmao limit 1;
  -- o Chanceler e o Venerável da Loja de teste ganham um usuário de fora desta Loja (só dentro do teste)
  select i.id, u.id as user_id into v_a from mandatos m join loja_cargos c on c.id = m.cargo_id and c.codigo = 'chanceler'
    join irmaos i on i.id = m.irmao_id,
    (select id from auth.users u where not exists (select 1 from irmaos x where x.user_id = u.id and x.loja_id = v_loja) order by id limit 1) u
    where m.loja_id = v_loja and current_date between m.inicio and m.fim limit 1;
  select i.id, u.id as user_id into v_b from mandatos m join loja_cargos c on c.id = m.cargo_id and c.codigo = 'veneravel'
    join irmaos i on i.id = m.irmao_id,
    (select id from auth.users u where not exists (select 1 from irmaos x where x.user_id = u.id and x.loja_id = v_loja) order by id desc limit 1) u
    where m.loja_id = v_loja and current_date between m.inicio and m.fim limit 1;
  if v_a.id is null or v_b.id is null or v_a.user_id = v_b.user_id then raise exception 'faltam Chanceler/Venerável no teste'; end if;
  update irmaos set user_id = v_a.user_id, admin_loja = false, situacao = 'ativo' where id = v_a.id;
  update irmaos set user_id = v_b.user_id, admin_loja = false, situacao = 'ativo' where id = v_b.id;
  if v_alvo in (v_a.id, v_b.id) then
    select id into v_alvo from irmaos where loja_id = v_loja and situacao = 'ativo' and id not in (v_vig_irmao, v_a.id, v_b.id) limit 1;
  end if;

  -- Vigilante: agenda e edita só a sessão de estudos online; não grava presença nem encerra
  perform set_config('request.jwt.claims', json_build_object('sub', v_vig, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  execute 'set local role authenticated';
  update sessoes set hora = '20:30' where id = v_s;
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'Vigilante devia continuar editando a sessão de estudos online'; end if;
  insert into sessoes (loja_id, tipo, grau, data, hora, status, modalidade, link_online)
    values (v_loja, 'estudos', 1, current_date + 5, '20:00', 'agendada', 'online', 'https://meet.google.com/outra');
  ok_ := false;
  begin
    update sessoes set modalidade = 'presencial', link_online = null where id = v_s;
  exception when raise_exception then ok_ := sqlerrm like 'O Vigilante agenda só sessão de estudos online%';
  end;
  if not ok_ then raise exception 'Vigilante não devia passar a sessão para presencial'; end if;
  ok_ := false;
  begin
    insert into sessoes (loja_id, tipo, grau, data, hora, status, modalidade) values (v_loja, 'estudos', 1, current_date + 6, '20:00', 'agendada', 'presencial');
  exception when raise_exception then ok_ := sqlerrm like 'O Vigilante agenda só sessão de estudos online%';
  end;
  if not ok_ then raise exception 'Vigilante não devia agendar estudos presencial'; end if;
  ok_ := false;
  begin
    insert into sessoes (loja_id, tipo, grau, data, hora, status, modalidade) values (v_loja, 'ordinaria', 1, current_date + 6, '20:00', 'agendada', 'presencial');
  exception when raise_exception or insufficient_privilege then ok_ := true;
  end;
  if not ok_ then raise exception 'Vigilante não devia agendar sessão ordinária'; end if;
  ok_ := false;
  begin
    insert into presencas (loja_id, sessao_id, irmao_id, situacao) values (v_loja, v_s, v_alvo, 'ausente');
  exception when insufficient_privilege then ok_ := true;
  end;
  if not ok_ then raise exception 'Vigilante não devia gravar presença'; end if;
  ok_ := false;
  begin
    update sessoes set status = 'realizada' where id = v_s;
  exception when raise_exception then ok_ := sqlerrm like 'Só o Venerável ou o Chanceler%';
  end;
  if not ok_ then raise exception 'Vigilante não devia encerrar a sessão'; end if;
  execute 'reset role';

  -- Chanceler: grava presença e encerra
  perform set_config('request.jwt.claims', json_build_object('sub', v_a.user_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  execute 'set local role authenticated';
  if not public.pode_fazer_chamada(v_loja) then raise exception 'Chanceler devia poder fazer a chamada'; end if;
  insert into sessoes (loja_id, tipo, grau, data, hora, status, modalidade) values (v_loja, 'estudos', 1, current_date + 6, '20:00', 'agendada', 'presencial');
  insert into presencas (loja_id, sessao_id, irmao_id, situacao) values (v_loja, v_s, v_alvo, 'presente');
  update sessoes set status = 'realizada' where id = v_s;
  update sessoes set status = 'agendada' where id = v_s;
  execute 'reset role';

  -- Venerável: também grava presença e encerra
  perform set_config('request.jwt.claims', json_build_object('sub', v_b.user_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  execute 'set local role authenticated';
  if not public.pode_fazer_chamada(v_loja) then raise exception 'Venerável devia poder fazer a chamada'; end if;
  update presencas set situacao = 'justificada', justificativa = 'teste' where sessao_id = v_s and irmao_id = v_alvo;
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'Venerável devia corrigir a presença'; end if;
  update sessoes set status = 'realizada' where id = v_s;
  execute 'reset role';

  -- aviso de sessão em aberto: vai ao Chanceler, não ao Vigilante
  update sessoes set status = 'agendada' where id = v_s;
  perform private.avisos_sessao_aberta();
  if exists (select 1 from notificacoes where tipo = 'sessao_aberta' and referencia = v_s and irmao_id = v_vig_irmao) then
    raise exception 'Vigilante não devia receber o aviso de sessão aberta';
  end if;
  if not exists (select 1 from notificacoes where tipo = 'sessao_aberta' and referencia = v_s and irmao_id = v_a.id) then
    raise exception 'Chanceler devia receber o aviso de sessão aberta';
  end if;
  raise exception 'ROLLBACK_OK';
end $$;
