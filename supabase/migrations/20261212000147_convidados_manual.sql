-- Convidados (0146), sem o WhatsApp da Loja conectado: quem gere a sessão manda o convite pelo próprio WhatsApp
-- (link wa.me, como na convocação manual) e marca a resposta que recebeu. Pelo WhatsApp da Loja a resposta vem
-- sozinha pelos botões, então lá a marcação à mão não aparece.

alter table public.sessao_convidados add column canal text check (canal in ('whatsapp', 'manual'));
update public.sessao_convidados set canal = 'whatsapp' where enviado_em is not null and canal is null;

create or replace function public.convites_marcar(p_ids uuid[], p_status text, p_usuario uuid, p_erro text default null) returns void
language sql security definer set search_path = '' as $$
  update public.sessao_convidados
     set status = p_status, erro = p_erro,
         enviado_em = case when p_status = 'enviado' then now() else enviado_em end,
         enviado_por = case when p_status = 'enviado' then p_usuario else enviado_por end,
         canal = case when p_status = 'enviado' then 'whatsapp' else canal end
   where id = any (p_ids)
$$;

/** Convite mandado à mão (WhatsApp de quem convoca): grava a mensagem e marca como enviado. */
create function public.convite_enviado_manual(p_id uuid, p_mensagem text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  r record;
begin
  select sc.id, sc.sessao_id, s.status into r
  from public.sessao_convidados sc join public.sessoes s on s.id = sc.sessao_id where sc.id = p_id;
  if r.id is null or not public.pode_gerir_sessao(r.sessao_id) then raise exception 'Sem permissão para convidar nesta sessão.'; end if;
  if r.status <> 'agendada' then raise exception 'A sessão não está agendada.'; end if;
  update public.sessao_convidados
     set mensagem = nullif(trim(coalesce(p_mensagem, '')), ''), status = 'enviado', erro = null,
         enviado_em = now(), enviado_por = auth.uid(), canal = 'manual'
   where id = p_id;
end $$;
revoke execute on function public.convite_enviado_manual(uuid, text) from public, anon;
grant execute on function public.convite_enviado_manual(uuid, text) to authenticated;

/** Resposta que o convidado deu fora do WhatsApp da Loja (só convite manual; quem gere a sessão). */
create function public.convite_marcar_resposta(p_id uuid, p_resposta text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  r record;
begin
  if p_resposta not in ('vou', 'nao_vou') then raise exception 'Resposta inválida.'; end if;
  select sc.id, sc.sessao_id, sc.canal into r from public.sessao_convidados sc where sc.id = p_id;
  if r.id is null or not public.pode_gerir_sessao(r.sessao_id) then raise exception 'Sem permissão nesta sessão.'; end if;
  if r.canal is distinct from 'manual' then raise exception 'Pelo WhatsApp da Loja a resposta vem pelos botões.'; end if;
  update public.sessao_convidados set resposta = p_resposta, respondido_em = now() where id = p_id;
end $$;
revoke execute on function public.convite_marcar_resposta(uuid, text) from public, anon;
grant execute on function public.convite_marcar_resposta(uuid, text) to authenticated;
