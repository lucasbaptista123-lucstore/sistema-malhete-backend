-- 0154: textos da resposta à convocação (Lucas, 22/12). Os botões do WhatsApp passam a "Estarei presente" e
-- "Não comparecerei" (cabem nos 20 caracteres do botão); na tela é "Não poderei comparecer".
-- Quem digita a frase em vez de tocar no botão: vale a forma nova, a da tela e as antigas (há mensagens já enviadas),
-- com ou sem acento, pontuação ou o emoji do botão. Uma lista só para o irmão da Loja e para o convidado.

/** 'sim', 'nao' ou nulo (o texto não é uma resposta de presença). */
create function private.resposta_presenca(p_texto text) returns text
language sql immutable set search_path = '' as $$
  select case
    when t in ('1', 'sim', 'vou', 'confirmo', 'presente', 'estarei presente', 'sim estarei presente', 'vou comparecer') then 'sim'
    when t in ('2', 'nao', 'nao vou', 'nao posso', 'nao poderei ir', 'nao poderei comparecer', 'nao comparecerei') then 'nao'
  end
  from (select trim(regexp_replace(translate(lower(normalize(coalesce(p_texto, ''), nfc)), 'áàâãéêíóôõúç', 'aaaaeeiooouc'),
                                   '[^a-z0-9]+', ' ', 'g')) as t) x
$$;
revoke execute on function private.resposta_presenca(text) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.whatsapp_texto(p_loja uuid, p_telefone text, p_texto text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  c public.whatsapp_conversas;
  d public.envio_destinatarios;
  e public.envios;
  v_txt text := lower(trim(coalesce(p_texto, '')));
  v_resp text;
begin
  if v_txt = '' then return null; end if;

  v_resp := 'rsvp:' || private.resposta_presenca(p_texto);
  if v_resp is not null then
    select d2.* into d from public.envio_destinatarios d2
    join public.envios e2 on e2.id = d2.envio_id and e2.tipo = 'convocacao'
    join public.sessoes s on s.id = e2.sessao_id and s.status = 'agendada' and s.data >= current_date
    where d2.loja_id = p_loja and public.tel_chave(d2.telefone) = public.tel_chave(p_telefone)
    order by e2.criado_em desc limit 1;
    if d.id is not null then
      return public.whatsapp_botao(p_loja, p_telefone, v_resp || ':' || d.token);
    end if;
  end if;

  -- a conversa do Tronco (valor) é respondida por whatsapp_tronco_texto
  select * into c from public.whatsapp_conversas where loja_id = p_loja and telefone = public.tel_chave(p_telefone) and expira_em > now()
    and estado <> 'tronco_valor';
  if c.loja_id is null then return null; end if;

  select * into d from public.envio_destinatarios where id = c.destinatario_id;
  select * into e from public.envios where id = d.envio_id;
  delete from public.whatsapp_conversas where loja_id = c.loja_id and telefone = c.telefone;

  if c.estado = 'motivo_rsvp' then
    update public.confirmacoes set motivo = left(trim(p_texto), 1000)
    where sessao_id = e.sessao_id and irmao_id = d.irmao_id and resposta = 'nao_vou' and motivo is null;
    return 'Obrigado, irmão. Registrado.';
  end if;

  perform private.registrar_justificativa(e.loja_id, e.sessao_id, d.irmao_id, p_texto, 'whatsapp');
  return 'Obrigado, irmão. Sua justificativa foi registrada para conhecimento do Venerável Mestre.';
end $function$;

create or replace function public.convite_texto(p_loja uuid, p_telefone text, p_texto text) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_resp text;
  v_tok text;
begin
  v_resp := private.resposta_presenca(p_texto);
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
