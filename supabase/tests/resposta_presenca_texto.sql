-- 0154: frases digitadas na resposta à convocação (irmão) e ao convite (irmão de outra Loja).
-- Esperado: RESULTADO sem nenhum ERRO.
do $$
declare
  u uuid := gen_random_uuid(); l uuid; i_m uuid; s1 uuid; env uuid; c uuid; f text; t text; r text := ''; n int := 0;
  sims text[] := array['1','sim','Vou','confirmo','presente','Sim, estarei presente','Estarei presente','✅ Estarei presente','estarei presente.'];
  naos text[] := array['2','não','nao vou','Não vou','não posso','Não poderei ir','nao poderei ir','Não poderei comparecer','Não comparecerei','❌ Não comparecerei','nao comparecerei!'];
  outros text[] := array['oi','30','Estarei presente se der','Não comparecerei por motivo de viagem','','👍'];
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at) values (u, 'resp_pres@t.com', 'authenticated', 'authenticated', now());
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  l := public.criar_loja('Loja Resp', '1', (select id from public.orientes where nome = 'GOB-SP'), (select id from public.ritos where sigla = 'REAA'), 'X', 'SP', 'Venerável Teste');
  select id into i_m from public.irmaos where loja_id = l limit 1;
  update public.irmaos set telefone = '12900000001' where id = i_m;
  insert into public.sessoes (loja_id, data, hora, grau, tipo) values (l, current_date + 5, '20:00', 1, 'ordinaria') returning id into s1;
  insert into public.envios (loja_id, sessao_id, tipo, mensagem) values (l, s1, 'convocacao', 'teste') returning id into env;
  insert into public.envio_destinatarios (loja_id, envio_id, irmao_id, telefone, status) values (l, env, i_m, '12900000001', 'enviado');
  insert into public.convidados (loja_id, nome, telefone, grau) values (l, 'Convidado Teste', '12900000002', 3) returning id into c;
  insert into public.sessao_convidados (loja_id, sessao_id, convidado_id, status, enviado_em) values (l, s1, c, 'enviado', now());

  foreach f in array sims || naos loop
    delete from public.confirmacoes where sessao_id = s1; delete from public.whatsapp_conversas where loja_id = l;
    update public.sessao_convidados set resposta = null where sessao_id = s1;
    perform public.whatsapp_texto(l, '12900000001', f);
    select resposta into t from public.confirmacoes where sessao_id = s1 and irmao_id = i_m;
    if t is distinct from (case when f = any(sims) then 'vou' else 'nao_vou' end) then r := r || format('ERRO irmão "%s"=%s | ', f, coalesce(t, 'nada')); end if;
    perform public.convite_texto(l, '12900000002', f);
    select resposta into t from public.sessao_convidados where sessao_id = s1;
    if t is distinct from (case when f = any(sims) then 'vou' else 'nao_vou' end) then r := r || format('ERRO convidado "%s"=%s | ', f, coalesce(t, 'nada')); end if;
    n := n + 1;
  end loop;
  foreach f in array outros loop
    delete from public.confirmacoes where sessao_id = s1; delete from public.whatsapp_conversas where loja_id = l;
    update public.sessao_convidados set resposta = null where sessao_id = s1;
    if public.whatsapp_texto(l, '12900000001', f) is not null or public.convite_texto(l, '12900000002', f) is not null
       or exists (select 1 from public.confirmacoes where sessao_id = s1) then r := r || format('ERRO aceitou "%s" | ', f); end if;
    n := n + 1;
  end loop;
  raise exception 'RESULTADO: % frases | %', n, coalesce(nullif(r, ''), 'tudo certo');
end $$;
