-- Irmãos convidados de outras Lojas (12/12, ideia do Lucas: "vejo nos grupos o pessoal convidando irmãos de outra
-- Loja para a sessão").
-- `convidados`: a lista da Loja, que cresce a cada convite (nome, telefone e grau obrigatórios; Loja, número, Oriente,
--   Potência e CIM opcionais). Qualquer irmão da Loja cadastra. Editar e tirar da lista: quem cadastrou ou quem
--   convoca. Nunca se apaga (ativo = false tira da lista e guarda o histórico das sessões).
-- `sessao_convidados`: quem foi chamado para cada sessão. Qualquer irmão INDICA (grau do convidado >= grau da sessão,
--   sessão agendada); só quem gere a sessão (pode_gerir_sessao: Venerável/Chanceler, Vigilante na de estudos online)
--   DISPARA, pela função whatsapp acao 'convidar' (mesmo /sender/advanced da convocação, 30 a 45 s entre mensagens).
--   Resposta pelos botões "Vou" / "Não poderei ir" (cv:sim|nao:<token>) ou por 1/2 em texto.
-- Na chamada, quem confirmou aparece em Visitantes e vira visitante com um toque (`convidado_chegou`).
-- Convidado não entra em frequência, cobrança nem vê nada da Loja.

create table public.convidados (
  id uuid primary key default gen_random_uuid(),
  loja_id uuid not null references public.lojas(id) on delete cascade,
  nome text not null check (length(trim(nome)) >= 3),
  telefone text not null check (length(regexp_replace(telefone, '\D', '', 'g')) between 10 and 13),
  grau smallint not null check (grau between 1 and 3),
  mestre_instalado boolean not null default false,
  loja_origem text,
  numero_loja text,
  oriente text,
  potencia text,
  cim text,
  observacoes text,
  ativo boolean not null default true,
  criado_por uuid default auth.uid() references auth.users(id),
  criado_em timestamptz not null default now()
);
create index on public.convidados (loja_id, nome);
create index on public.convidados (criado_por);
-- o mesmo irmão não entra duas vezes na lista (pelo telefone)
create unique index convidados_tel_unico on public.convidados (loja_id, public.tel_chave(telefone)) where ativo;
alter table public.convidados enable row level security;

create table public.sessao_convidados (
  id uuid primary key default gen_random_uuid(),
  loja_id uuid not null references public.lojas(id) on delete cascade,
  sessao_id uuid not null references public.sessoes(id) on delete cascade,
  convidado_id uuid not null references public.convidados(id),
  indicado_por uuid references public.irmaos(id),
  token text not null unique default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  status text not null default 'indicado' check (status in ('indicado', 'enviado', 'falhou', 'sem_telefone')),
  mensagem text,
  enviado_em timestamptz,
  enviado_por uuid references auth.users(id),
  erro text,
  resposta text check (resposta in ('vou', 'nao_vou')),
  respondido_em timestamptz,
  visitante_id uuid references public.visitantes(id) on delete set null,
  criado_em timestamptz not null default now(),
  unique (sessao_id, convidado_id)
);
create index on public.sessao_convidados (loja_id);
create index on public.sessao_convidados (convidado_id);
create index on public.sessao_convidados (indicado_por);
alter table public.sessao_convidados enable row level security;

alter table public.visitantes add column convidado_id uuid references public.convidados(id);
create index on public.visitantes (convidado_id);

/** Quem convoca (para editar a lista de convidados de qualquer um). */
create function public.convoca_sessoes(p_loja uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.tem_permissao(p_loja, 'sessoes.convocar') or public.tem_permissao(p_loja, 'chancelaria.editar')
$$;
revoke execute on function public.convoca_sessoes(uuid) from public, anon;
grant execute on function public.convoca_sessoes(uuid) to authenticated;

-- lista: toda a Loja lê e cadastra; edita quem cadastrou ou quem convoca
create policy le on public.convidados for select to authenticated
  using ((select public.pode_ver_grau(loja_id, 1::smallint)));
create policy cadastra on public.convidados for insert to authenticated
  with check ((select public.pode_ver_grau(loja_id, 1::smallint)) and criado_por = (select auth.uid()) and ativo);
create policy edita on public.convidados for update to authenticated
  using ((select public.convoca_sessoes(loja_id)) or criado_por = (select auth.uid()))
  with check ((select public.convoca_sessoes(loja_id)) or criado_por = (select auth.uid()));

-- convites: toda a Loja lê; gravação só pelas funções
create policy le on public.sessao_convidados for select to authenticated
  using ((select public.pode_ver_grau(loja_id, 1::smallint)));

grant select, insert, update on public.convidados to authenticated;
grant select on public.sessao_convidados to authenticated;

/** Telefone e nome arrumados ao gravar; Loja não muda. */
create function private.convidado_normalizar() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and new.loja_id <> old.loja_id then raise exception 'A Loja do convidado não muda.'; end if;
  if tg_op = 'UPDATE' and new.criado_por is distinct from old.criado_por then new.criado_por := old.criado_por; end if;
  new.nome := regexp_replace(trim(new.nome), '\s+', ' ', 'g');
  new.telefone := regexp_replace(new.telefone, '\D', '', 'g');
  new.loja_origem := nullif(trim(coalesce(new.loja_origem, '')), '');
  new.numero_loja := nullif(trim(coalesce(new.numero_loja, '')), '');
  new.oriente := nullif(trim(coalesce(new.oriente, '')), '');
  new.potencia := nullif(trim(coalesce(new.potencia, '')), '');
  new.cim := nullif(trim(coalesce(new.cim, '')), '');
  if new.grau < 3 then new.mestre_instalado := false; end if;
  return new;
end $$;
create trigger aa_normalizar before insert or update on public.convidados
  for each row execute function private.convidado_normalizar();

create trigger auditoria after insert or update or delete on public.convidados
  for each row execute function public.registrar_auditoria();
create trigger auditoria after insert or update or delete on public.sessao_convidados
  for each row execute function public.registrar_auditoria();

/**
 * Indica convidados da lista para uma sessão (qualquer irmão da Loja). Só sessão agendada, de hoje em diante, e
 * convidado ativo com grau igual ou maior que o da sessão. Quem já está na sessão fica como está.
 */
create function public.indicar_convidados(p_sessao uuid, p_convidados uuid[]) returns int
language plpgsql security definer set search_path = '' as $$
declare
  s record;
  v_irmao uuid;
  n int;
begin
  select * into s from public.sessoes where id = p_sessao;
  if s.id is null or not public.pode_ver_grau(s.loja_id, s.grau) then raise exception 'Sessão não encontrada.'; end if;
  if s.status <> 'agendada' or s.data < (now() at time zone 'America/Sao_Paulo')::date then
    raise exception 'Só dá para convidar para sessão agendada que ainda não aconteceu.';
  end if;
  v_irmao := public.meu_irmao_id(s.loja_id);
  if exists (select 1 from unnest(p_convidados) x(id)
             where not exists (select 1 from public.convidados c
                               where c.id = x.id and c.loja_id = s.loja_id and c.ativo and c.grau >= s.grau)) then
    raise exception 'Convidado sem o grau desta sessão ou fora da lista da Loja.';
  end if;
  insert into public.sessao_convidados (loja_id, sessao_id, convidado_id, indicado_por)
  select s.loja_id, s.id, x.id, v_irmao from unnest(p_convidados) x(id)
  on conflict (sessao_id, convidado_id) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.indicar_convidados(uuid, uuid[]) from public, anon;
grant execute on function public.indicar_convidados(uuid, uuid[]) to authenticated;

/** Tira um convidado da sessão: quem indicou (antes do envio) ou quem gere a sessão. */
create function public.retirar_convidado(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  r record;
begin
  select sc.*, s.status as s_status into r
  from public.sessao_convidados sc join public.sessoes s on s.id = sc.sessao_id where sc.id = p_id;
  if r.id is null then raise exception 'Convite não encontrado.'; end if;
  if not (public.pode_gerir_sessao(r.sessao_id)
          or (r.indicado_por = public.meu_irmao_id(r.loja_id) and r.enviado_em is null)) then
    raise exception 'Só quem indicou (antes do envio) ou quem convoca tira o convidado.';
  end if;
  if r.visitante_id is not null then raise exception 'Ele já foi registrado como visitante na sessão.'; end if;
  delete from public.sessao_convidados where id = p_id;
end $$;
revoke execute on function public.retirar_convidado(uuid) from public, anon;
grant execute on function public.retirar_convidado(uuid) to authenticated;

/**
 * Prepara o disparo (quem gere a sessão): grava a mensagem nos convites escolhidos, que voltam para 'indicado' se
 * tinham falhado. Devolve quantos vão. O envio é feito pela função whatsapp (acao 'convidar').
 */
create function public.convites_preparar(p_sessao uuid, p_ids uuid[], p_mensagem text) returns int
language plpgsql security definer set search_path = '' as $$
declare
  s record;
  n int;
begin
  select * into s from public.sessoes where id = p_sessao;
  if s.id is null or not public.pode_gerir_sessao(p_sessao) then raise exception 'Sem permissão para convidar nesta sessão.'; end if;
  if s.status <> 'agendada' then raise exception 'A sessão não está agendada.'; end if;
  if coalesce(trim(p_mensagem), '') = '' then raise exception 'Escreva a mensagem do convite.'; end if;
  update public.sessao_convidados
     set mensagem = trim(p_mensagem), status = 'indicado', erro = null
   where sessao_id = p_sessao and id = any (p_ids);
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.convites_preparar(uuid, uuid[], text) from public, anon;
grant execute on function public.convites_preparar(uuid, uuid[], text) to authenticated;

/** Marca o resultado do disparo (só o servidor). */
create function public.convites_marcar(p_ids uuid[], p_status text, p_usuario uuid, p_erro text default null) returns void
language sql security definer set search_path = '' as $$
  update public.sessao_convidados
     set status = p_status, erro = p_erro,
         enviado_em = case when p_status = 'enviado' then now() else enviado_em end,
         enviado_por = case when p_status = 'enviado' then p_usuario else enviado_por end
   where id = any (p_ids)
$$;
revoke execute on function public.convites_marcar(uuid[], text, uuid, text) from public, anon, authenticated;
grant execute on function public.convites_marcar(uuid[], text, uuid, text) to service_role;

create function private.convite_resposta_texto(p_resposta text, p_nome text, p_data date, p_hora time) returns text
language sql immutable set search_path = '' as $$
  select case when p_resposta = 'vou'
    then 'Obrigado, Ir∴ ' || private.primeiro_nome(p_nome) || '. Sua presença está confirmada para ' ||
         to_char(p_data, 'DD/MM') || coalesce(', às ' || to_char(p_hora, 'HH24:MI'), '') || '.'
    else 'Entendido, Ir∴ ' || private.primeiro_nome(p_nome) || '. Fica para uma próxima.' end
$$;

/**
 * Resposta do convidado pelo botão (cv:sim|nao:<token>), chamada pelo whatsapp-webhook. Confere a Loja e o telefone
 * de quem tocou. Pode mudar a resposta até o dia da sessão. Devolve o texto de resposta (ou nulo: não é convite).
 */
create function public.convite_responder(p_loja uuid, p_telefone text, p_token text, p_resposta text) returns text
language plpgsql security definer set search_path = '' as $$
declare
  r record;
  v_resp text := case when p_resposta in ('sim', 'vou') then 'vou' when p_resposta in ('nao', 'nao_vou') then 'nao_vou' end;
begin
  if v_resp is null then return null; end if;
  select sc.id, sc.resposta, c.nome, c.telefone, s.data, s.hora, s.status into r
  from public.sessao_convidados sc
  join public.convidados c on c.id = sc.convidado_id
  join public.sessoes s on s.id = sc.sessao_id
  where sc.token = p_token and sc.loja_id = p_loja;
  if r.id is null or public.tel_chave(r.telefone) <> public.tel_chave(p_telefone) then return null; end if;
  if r.status = 'cancelada' then return 'Esta sessão foi cancelada.'; end if;
  if r.status = 'realizada' or r.data < (now() at time zone 'America/Sao_Paulo')::date then
    return 'Esta sessão já aconteceu.';
  end if;
  if r.resposta is distinct from v_resp then
    update public.sessao_convidados set resposta = v_resp, respondido_em = now() where id = r.id;
  end if;
  return private.convite_resposta_texto(v_resp, r.nome, r.data, r.hora);
end $$;
revoke execute on function public.convite_responder(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.convite_responder(uuid, text, text, text) to service_role;

/**
 * Resposta em texto ("1", "2", "sim", "não") de quem não é irmão da Loja: vale para o convite enviado mais recente
 * de sessão que ainda não aconteceu. Nulo quando não se aplica (o webhook segue o fluxo normal).
 */
create function public.convite_texto(p_loja uuid, p_telefone text, p_texto text) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_t text := lower(trim(regexp_replace(coalesce(p_texto, ''), '[.!]+$', '')));
  v_resp text;
  v_tok text;
begin
  v_resp := case when v_t in ('1', 'sim', 'vou', 'confirmo', 'sim, estarei presente') then 'sim'
                 when v_t in ('2', 'nao', 'não', 'não vou', 'nao vou', 'não poderei ir') then 'nao' end;
  if v_resp is null then return null; end if;
  if exists (select 1 from public.irmaos i where i.loja_id = p_loja and public.tel_chave(i.telefone) = public.tel_chave(p_telefone)) then
    return null;
  end if;
  select sc.token into v_tok
  from public.sessao_convidados sc
  join public.convidados c on c.id = sc.convidado_id
  join public.sessoes s on s.id = sc.sessao_id
  where sc.loja_id = p_loja and sc.status = 'enviado' and s.status = 'agendada'
    and s.data >= (now() at time zone 'America/Sao_Paulo')::date
    and public.tel_chave(c.telefone) = public.tel_chave(p_telefone)
  order by sc.enviado_em desc limit 1;
  if v_tok is null then return null; end if;
  return public.convite_responder(p_loja, p_telefone, v_tok, v_resp);
end $$;
revoke execute on function public.convite_texto(uuid, text, text) from public, anon, authenticated;
grant execute on function public.convite_texto(uuid, text, text) to service_role;

/** Na chamada: o convidado chegou. Cria o visitante com os dados da lista (quem faz a chamada). */
create function public.convidado_chegou(p_id uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  r record;
  v_vis uuid;
begin
  select sc.id, sc.loja_id, sc.sessao_id, sc.visitante_id, sc.convidado_id, c.nome, c.grau, c.mestre_instalado,
         c.loja_origem, c.numero_loja, c.oriente, c.potencia, c.cim, c.telefone into r
  from public.sessao_convidados sc join public.convidados c on c.id = sc.convidado_id where sc.id = p_id;
  if r.id is null then raise exception 'Convite não encontrado.'; end if;
  if not public.pode_fazer_chamada(r.loja_id) then raise exception 'Só quem faz a chamada registra o visitante.'; end if;
  if r.visitante_id is not null then return r.visitante_id; end if;
  insert into public.visitantes (loja_id, sessao_id, nome, grau, mestre_instalado, loja_origem, numero_loja, oriente,
                                 potencia, cim, telefone, convidado_id)
  values (r.loja_id, r.sessao_id, r.nome, r.grau, r.mestre_instalado, r.loja_origem, r.numero_loja, r.oriente,
          r.potencia, r.cim, r.telefone, r.convidado_id)
  returning id into v_vis;
  update public.sessao_convidados set visitante_id = v_vis where id = p_id;
  return v_vis;
end $$;
revoke execute on function public.convidado_chegou(uuid) from public, anon;
grant execute on function public.convidado_chegou(uuid) to authenticated;
