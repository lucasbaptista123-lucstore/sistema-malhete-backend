-- Sistema Malhete, 27/12, etapa 1 bloco 3: ágape na sessão e quem vai.
-- Quem confirma presença diz se fica para o ágape. Os irmãos veem só quem confirmou; quem não vai, quem não respondeu
-- e os motivos continuam só com o Chanceler e o Venerável (as funções novas não devolvem isso, nem em número).

alter table public.sessoes add column agape boolean not null default false;
alter table public.confirmacoes add column agape boolean, add column agape_perguntado_em timestamptz;
comment on column public.confirmacoes.agape is 'Fica para o ágape. Nulo: não respondeu.';
comment on column public.confirmacoes.agape_perguntado_em is 'Quando o WhatsApp perguntou se fica (pergunta uma vez só).';

-- sessão online não tem ágape; quem avisa que não vai deixa de ter resposta de ágape (vale para o sistema e o WhatsApp)
create or replace function private.sessao_online_sem_agape() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.modalidade = 'online' then new.agape := false; end if;
  return new;
end $$;
create trigger online_sem_agape before insert or update on public.sessoes
  for each row execute function private.sessao_online_sem_agape();

create or replace function private.confirmacao_agape() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.resposta <> 'vou' then new.agape := null; end if;
  return new;
end $$;
create trigger so_quem_vai_tem_agape before insert or update on public.confirmacoes
  for each row execute function private.confirmacao_agape();

drop function public.responder_convocacao(uuid, text, text);
create function public.responder_convocacao(
  p_sessao uuid, p_resposta text, p_motivo text default null, p_agape boolean default null
) returns void
language plpgsql security definer set search_path = '' as $$
declare
  s public.sessoes;
  v_irmao uuid;
  c public.confirmacoes;
begin
  select * into s from public.sessoes where id = p_sessao;
  v_irmao := public.meu_irmao_id(s.loja_id);
  if s.id is null or v_irmao is null or not public.pode_ver_grau(s.loja_id, s.grau) then raise exception 'Sessão não encontrada'; end if;
  if s.status <> 'agendada' then raise exception 'A sessão já foi realizada ou cancelada'; end if;
  if p_resposta is null or p_resposta not in ('vou', 'nao_vou') then raise exception 'Resposta inválida'; end if;
  -- duas abas ao mesmo tempo: uma espera a outra, e nenhuma resposta se perde calada
  perform pg_advisory_xact_lock(hashtextextended(p_sessao::text || v_irmao::text, 0));
  select * into c from public.confirmacoes where sessao_id = p_sessao and irmao_id = v_irmao;
  if c.id is null then
    perform private.registrar_confirmacao(s.loja_id, s.id, v_irmao, p_resposta, p_motivo, 'sistema');
  elsif c.resposta <> p_resposta then
    perform private.mudar_confirmacao(c.id, p_resposta, p_motivo, 'sistema');
  elsif c.resposta = 'nao_vou' and c.motivo is null and nullif(trim(coalesce(p_motivo, '')), '') is not null then
    update public.confirmacoes set motivo = left(trim(p_motivo), 1000) where id = c.id;
  elsif not (p_resposta = 'vou' and s.agape and p_agape is not null) then
    raise exception '%', private.resposta_existente(p_sessao, v_irmao);
  end if;
  if p_resposta = 'vou' and s.agape and p_agape is not null then
    update public.confirmacoes set agape = p_agape where sessao_id = p_sessao and irmao_id = v_irmao;
  end if;
end $$;
revoke all on function public.responder_convocacao(uuid, text, text, boolean) from public, anon;
grant execute on function public.responder_convocacao(uuid, text, text, boolean) to authenticated, service_role;

create function public.responder_agape(p_sessao uuid, p_fica boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare
  s public.sessoes;
  v_irmao uuid;
begin
  select * into s from public.sessoes where id = p_sessao;
  v_irmao := public.meu_irmao_id(s.loja_id);
  if s.id is null or v_irmao is null or not public.pode_ver_grau(s.loja_id, s.grau) then raise exception 'Sessão não encontrada'; end if;
  if p_fica is null then raise exception 'Resposta inválida'; end if;
  if s.status <> 'agendada' then raise exception 'A sessão já foi realizada ou cancelada'; end if;
  if not s.agape then raise exception 'Esta sessão não tem ágape'; end if;
  update public.confirmacoes set agape = p_fica where sessao_id = p_sessao and irmao_id = v_irmao and resposta = 'vou';
  if not found then raise exception 'Confirme primeiro a sua presença na sessão'; end if;
end $$;
revoke all on function public.responder_agape(uuid, boolean) from public, anon;
grant execute on function public.responder_agape(uuid, boolean) to authenticated, service_role;

-- só quem confirmou; sessão de grau acima do irmão não volta na lista
create function public.sessoes_confirmados(p_loja uuid, p_sessoes uuid[])
returns table (sessao_id uuid, confirmados integer, agape integer)
language sql stable security definer set search_path = '' as $$
  select s.id, count(c.id)::int, case when s.agape then count(c.id) filter (where c.agape)::int end
  from public.sessoes s
  left join public.confirmacoes c on c.sessao_id = s.id and c.resposta = 'vou'
  where s.loja_id = p_loja and s.id = any (p_sessoes)
    and (select public.meu_irmao_id(p_loja)) is not null and public.pode_ver_grau(p_loja, s.grau)
  group by s.id, s.agape
$$;
revoke all on function public.sessoes_confirmados(uuid, uuid[]) from public, anon;
grant execute on function public.sessoes_confirmados(uuid, uuid[]) to authenticated, service_role;

create function public.sessao_quem_vai(p_sessao uuid)
returns table (nome text, foto_caminho text, agape boolean)
language plpgsql stable security definer set search_path = '' as $$
declare
  s public.sessoes;
begin
  select * into s from public.sessoes where id = p_sessao;
  if s.id is null or public.meu_irmao_id(s.loja_id) is null or not public.pode_ver_grau(s.loja_id, s.grau) then
    raise exception 'Sessão não encontrada';
  end if;
  return query
    select i.nome, i.foto_caminho, case when s.agape then c.agape end
    from public.confirmacoes c join public.irmaos i on i.id = c.irmao_id
    where c.sessao_id = s.id and c.resposta = 'vou'
    order by i.nome;
end $$;
revoke all on function public.sessao_quem_vai(uuid) from public, anon;
grant execute on function public.sessao_quem_vai(uuid) to authenticated, service_role;

-- WhatsApp: depois de "Estarei presente" numa sessão com ágape, uma pergunta só. Devolve o token para os botões, ou nulo.
-- Sem botão (resposta escrita "1", "vou"), vale a confirmação que acabou de entrar.
create function public.whatsapp_agape_perguntar(p_loja uuid, p_telefone text, p_botao text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare
  d record;
begin
  if p_botao is not null and p_botao not like 'rsvp:sim:%' then return null; end if;
  select ed.token, ed.irmao_id, e.sessao_id into d
  from public.envio_destinatarios ed
  join public.envios e on e.id = ed.envio_id and e.tipo = 'convocacao'
  join public.sessoes s on s.id = e.sessao_id and s.status = 'agendada' and s.agape
  join public.confirmacoes c on c.sessao_id = s.id and c.irmao_id = ed.irmao_id and c.resposta = 'vou'
  where ed.loja_id = p_loja and public.tel_chave(ed.telefone) = public.tel_chave(p_telefone)
    and s.data >= (now() at time zone 'America/Sao_Paulo')::date
    and (ed.token = split_part(p_botao, ':', 3)
         or (p_botao is null and c.canal = 'whatsapp' and c.respondido_em > now() - interval '1 minute'))
  order by e.criado_em desc limit 1;
  if d.token is null then return null; end if;
  update public.confirmacoes set agape_perguntado_em = now()
  where sessao_id = d.sessao_id and irmao_id = d.irmao_id and resposta = 'vou' and agape is null and agape_perguntado_em is null;
  if not found then return null; end if;
  return d.token;
end $$;
revoke all on function public.whatsapp_agape_perguntar(uuid, text, text) from public, anon, authenticated;
grant execute on function public.whatsapp_agape_perguntar(uuid, text, text) to service_role;

-- "Fico" / "Não fico": pelo botão (token) ou escrito (sem token, vale a última pergunta feita a este telefone).
-- O texto é discreto: nada nele revela a Loja.
create function public.whatsapp_agape_responder(p_loja uuid, p_telefone text, p_fica boolean, p_token text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare
  r record;
begin
  if p_fica is null then return null; end if;
  select c.id, c.resposta, s.status, s.agape, s.data into r
  from public.envio_destinatarios ed
  join public.envios e on e.id = ed.envio_id and e.tipo = 'convocacao'
  join public.sessoes s on s.id = e.sessao_id
  join public.confirmacoes c on c.sessao_id = s.id and c.irmao_id = ed.irmao_id
  where ed.loja_id = p_loja and public.tel_chave(ed.telefone) = public.tel_chave(p_telefone)
    and case when p_token is null
          then c.agape_perguntado_em > now() - interval '3 days' and s.status = 'agendada' and c.resposta = 'vou'
          else ed.token = p_token end
  order by c.agape_perguntado_em desc nulls last limit 1;
  if r.id is null then return null; end if;
  if r.status <> 'agendada' or r.data < (now() at time zone 'America/Sao_Paulo')::date then
    return 'Esta reunião já foi ' || case r.status when 'cancelada' then 'cancelada' else 'realizada' end || '.';
  end if;
  if not r.agape then return 'Obrigado, irmão. Desta vez não haverá refeição depois da reunião.'; end if;
  if r.resposta <> 'vou' then return 'Você avisou que não poderá comparecer. Se mudou de ideia, confirme primeiro a sua presença.'; end if;
  update public.confirmacoes set agape = p_fica where id = r.id;
  return case when p_fica then 'Obrigado, irmão. Anotado: você fica para a refeição.'
              else 'Obrigado, irmão. Anotado: você não fica para a refeição.' end;
end $$;
revoke all on function public.whatsapp_agape_responder(uuid, text, boolean, text) from public, anon, authenticated;
grant execute on function public.whatsapp_agape_responder(uuid, text, boolean, text) to service_role;
