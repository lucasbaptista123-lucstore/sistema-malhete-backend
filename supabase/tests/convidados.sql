-- Convidados de outras Lojas: qualquer irmão cadastra e indica; grau da sessão vale; telefone não repete;
-- só quem gere a sessão prepara o envio; resposta pelo botão confere o telefone; 1/2 em texto; quem convoca edita
-- a lista; na chamada vira visitante.
do $$
declare u uuid := gen_random_uuid(); u1 uuid := gen_random_uuid();
  l uuid; i1 uuid; s1 uuid; s3 uuid; c1 uuid; c2 uuid; sc uuid; sc3 uuid; tok text; r text := ''; n int; t text; v uuid;
  reaa uuid;
begin
  select id into reaa from public.ritos where sigla = 'REAA';
  insert into auth.users (id, email, aud, role, email_confirmed_at) values
    (u, 'vm_cv@t.com', 'authenticated', 'authenticated', now()),
    (u1, 'ap_cv@t.com', 'authenticated', 'authenticated', now());
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  l := public.criar_loja('Loja Conv', '1', (select id from public.orientes where nome = 'GOB-SP'), reaa, 'X', 'SP', 'Venerável');
  reset role;
  perform set_config('malhete.sistema', 'on', true);
  insert into public.irmaos (loja_id, nome, grau, situacao, user_id, telefone) values (l, 'Irmão Aprendiz', 1, 'ativo', u1, '11988887777') returning id into i1;
  perform set_config('malhete.sistema', 'off', true);
  insert into public.sessoes (loja_id, tipo, grau, data, hora, local) values (l, 'ordinaria', 1, current_date + 5, '20:00', 'Templo') returning id into s1;
  insert into public.sessoes (loja_id, tipo, grau, data, hora) values (l, 'ordinaria', 3, current_date + 6, '20:00') returning id into s3;

  -- Aprendiz cadastra dois convidados e indica para a sessão de Aprendiz
  perform set_config('request.jwt.claims', json_build_object('sub', u1, 'role', 'authenticated')::text, true);
  set local role authenticated;
  insert into public.convidados (loja_id, nome, telefone, grau) values (l, '  José   da Silva ', '(12) 99111-2222', 3) returning id into c1;
  insert into public.convidados (loja_id, nome, telefone, grau, loja_origem) values (l, 'Pedro Souza', '12 99333-4444', 1, 'Loja Vizinha') returning id into c2;
  r := r || 'nome ' || (select nome || '/' || telefone from public.convidados where id = c1) || ' | ';
  begin insert into public.convidados (loja_id, nome, telefone, grau) values (l, 'José Outro', '5512991112222', 2);
    r := r || 'ERRO: telefone repetido | ';
  exception when unique_violation then r := r || 'telefone repetido barrado | '; end;
  begin insert into public.convidados (loja_id, nome, telefone) values (l, 'Sem Grau', '12999990000');
    r := r || 'ERRO: sem grau | ';
  exception when not_null_violation then r := r || 'grau obrigatório | '; end;
  n := public.indicar_convidados(s1, array[c1, c2]);
  r := r || 'indicou ' || n || ' | ';
  n := public.indicar_convidados(s1, array[c1]);
  r := r || 'repetido ' || n || ' | ';
  begin perform public.indicar_convidados(s3, array[c2]); r := r || 'ERRO: Aprendiz em sessão de Mestre | ';
  exception when others then r := r || 'grau da sessão vale | '; end;
  begin perform public.convites_preparar(s1, array(select id from public.sessao_convidados where sessao_id = s1), 'Oi');
    r := r || 'ERRO: Aprendiz disparou | ';
  exception when others then r := r || 'Aprendiz não dispara | '; end;
  -- o Aprendiz edita o que cadastrou
  update public.convidados set oriente = 'Taubaté' where id = c1;
  r := r || 'criador edita ' || (select coalesce(oriente, '-') from public.convidados where id = c1) || ' | ';
  reset role;
  select id, token into sc, tok from public.sessao_convidados where sessao_id = s1 and convidado_id = c1;

  -- Venerável prepara o envio; resposta pelo botão
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  n := public.convites_preparar(s1, array[sc], 'Ir∴ {nome}, venha.');
  r := r || 'preparou ' || n || ' | ';
  update public.convidados set observacoes = 'amigo do Aprendiz' where id = c2;
  r := r || 'VM edita lista ' || (select coalesce(observacoes, '-') from public.convidados where id = c2) || ' | ';
  reset role;
  perform public.convites_marcar(array[sc], 'enviado', u);
  t := public.convite_responder(l, '5512900000000', tok, 'sim');
  r := r || 'outro telefone ' || coalesce(t, 'nulo') || ' | ';
  t := public.convite_responder(l, '+55 (12) 99111-2222', tok, 'sim');
  r := r || 'botão: ' || t || ' | ';
  t := public.convite_texto(l, '12991112222', '2');
  r := r || 'texto 2: ' || coalesce(t, 'nulo') || ' -> ' || (select resposta from public.sessao_convidados where id = sc) || ' | ';
  t := public.convite_texto(l, '11988887777', '1');
  r := r || 'irmão do quadro no texto: ' || coalesce(t, 'nulo') || ' | ';
  perform public.convite_responder(l, '12991112222', tok, 'sim');

  -- leitura pela Loja: Aprendiz vê o convite e a resposta
  perform set_config('request.jwt.claims', json_build_object('sub', u1, 'role', 'authenticated')::text, true);
  set local role authenticated;
  r := r || 'Aprendiz vê ' || (select count(*) from public.sessao_convidados where sessao_id = s1) || ' convites | ';
  begin perform public.convidado_chegou(sc); r := r || 'ERRO: Aprendiz registrou visitante | ';
  exception when others then r := r || 'Aprendiz não faz chamada | '; end;
  begin update public.convidados set nome = 'Trocado' where id = (select id from public.convidados where loja_id = l and nome = 'Pedro Souza');
    r := r || 'update de outro (ok, é dele) | ';
  exception when others then r := r || 'ERRO update | '; end;
  reset role;

  -- chamada: Venerável registra o convidado como visitante
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v := public.convidado_chegou(sc);
  r := r || 'visitante ' || (select nome || ' grau ' || grau || ' conv ' || (convidado_id = c1) from public.visitantes where id = v) || ' | ';
  r := r || 'de novo mesmo id ' || (public.convidado_chegou(sc) = v) || ' | ';
  begin perform public.retirar_convidado(sc); r := r || 'ERRO: retirou com visitante | ';
  exception when others then r := r || 'não retira quem veio | '; end;
  reset role;

  -- sem WhatsApp da Loja (0147): Venerável manda à mão e marca a resposta; botão não vale para manual
  select id into sc3 from public.sessao_convidados where sessao_id = s1 and convidado_id = c2;
  perform set_config('request.jwt.claims', json_build_object('sub', u1, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.convite_enviado_manual(sc3, 'oi'); r := r || 'ERRO: Aprendiz mandou manual | ';
  exception when others then r := r || 'Aprendiz não manda manual | '; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.convite_marcar_resposta(sc, 'vou'); r := r || 'ERRO: marcou resposta de convite pelo WhatsApp | ';
  exception when others then r := r || 'convite pelo WhatsApp não se marca à mão | '; end;
  perform public.convite_enviado_manual(sc3, 'Ir∴ {nome}, venha.');
  perform public.convite_marcar_resposta(sc3, 'vou');
  r := r || 'manual ' || (select canal || '/' || status || '/' || resposta from public.sessao_convidados where id = sc3) || ' | ';
  reset role;

  -- outra Loja não vê
  insert into auth.users (id, email, aud, role, email_confirmed_at) values ('00000000-0000-0000-0000-00000000c0c0', 'fora_cv@t.com', 'authenticated', 'authenticated', now());
  perform set_config('request.jwt.claims', json_build_object('sub', '00000000-0000-0000-0000-00000000c0c0', 'role', 'authenticated')::text, true);
  set local role authenticated;
  r := r || 'fora vê ' || (select count(*) from public.convidados where loja_id = l) || ' | ';
  reset role;

  raise exception 'RESULTADO: %', r;
end $$;
