-- 0165: trava entre Lojas. Fora da Loja, meu_irmao_id é nulo, a comparação dá nulo e "if not (nulo)" não recusa.
-- Quem tivesse login em qualquer Loja e o código da conta ou do irmão lia o recibo e o extrato de outra Loja e tirava convidado.
-- Mesma falha, sem caminho aberto na prática: validar_trabalho (a regra da tabela já barra) e pedir_justificativas
-- (sessão de outra Loja passava e criava um envio vazio na própria). Só muda a trava; o resto de cada função é igual.
-- Não depende da 0159 à 0164. Volta: supabase/volta/0165_trava_entre_lojas.sql. Teste: supabase/tests/isolamento_entre_lojas.sql.

CREATE OR REPLACE FUNCTION public.recibo_titulo(p_titulo uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  t public.titulos;
  r jsonb;
begin
  select * into t from public.titulos where id = p_titulo;
  if t.id is null or t.natureza <> 'receber' or t.irmao_id is null
     or not coalesce(public.tem_permissao(t.loja_id, 'tesouraria.ler') or t.irmao_id = public.meu_irmao_id(t.loja_id), false) then
    raise exception 'Recibo não disponível';
  end if;
  if t.valor_pago <= 0 then raise exception 'Este título ainda não foi pago'; end if;
  select jsonb_build_object(
    'numero', upper(left(replace(t.id::text, '-', ''), 10)),
    'descricao', t.descricao,
    'competencia', t.competencia,
    'vencimento', t.vencimento,
    'valor', t.valor,
    'valor_pago', t.valor_pago,
    'quitado', t.valor_pago >= t.valor,
    'irmao', jsonb_build_object('nome', i.nome, 'cpf', i.cpf, 'cim', i.cim),
    'loja', jsonb_build_object('nome', trim(l.nome) || coalesce(' nº ' || l.numero, ''), 'cidade', l.cidade, 'uf', l.uf, 'cnpj', l.cnpj),
    'pagamentos', coalesce((
      select jsonb_agg(jsonb_build_object('data', b.data, 'valor', b.valor, 'abatimento', b.abatimento) order by b.data)
      from public.lancamentos b
      where b.titulo_id = t.id and b.estorno_de is null
        and not exists (select 1 from public.lancamentos e where e.estorno_de = b.id)), '[]'::jsonb),
    'tesoureiro', (
      select v.nome from public.mandatos m join public.loja_cargos c on c.id = m.cargo_id join public.irmaos v on v.id = m.irmao_id
      where m.loja_id = t.loja_id and c.codigo = 'tesoureiro' and current_date between m.inicio and m.fim limit 1))
  into r
  from public.irmaos i, public.lojas l
  where i.id = t.irmao_id and l.id = t.loja_id;
  return r;
end $function$;

CREATE OR REPLACE FUNCTION private.ve_financeiro_irmao(p_loja uuid, p_irmao uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce(p_irmao = (select public.meu_irmao_id(p_loja))
      or public.tem_permissao(p_loja, 'tesouraria.ler'), false)
$function$;

CREATE OR REPLACE FUNCTION public.retirar_convidado(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  r record;
begin
  select sc.*, s.status as s_status into r
  from public.sessao_convidados sc join public.sessoes s on s.id = sc.sessao_id where sc.id = p_id;
  if r.id is null then raise exception 'Convite não encontrado.'; end if;
  if not coalesce(public.pode_gerir_sessao(r.sessao_id)
          or (r.indicado_por = public.meu_irmao_id(r.loja_id) and r.enviado_em is null), false) then
    raise exception 'Só quem indicou (antes do envio) ou quem convoca tira o convidado.';
  end if;
  if r.visitante_id is not null then raise exception 'Ele já foi registrado como visitante na sessão.'; end if;
  delete from public.sessao_convidados where id = p_id;
end $function$;

CREATE OR REPLACE FUNCTION public.validar_trabalho()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_eu uuid;
begin
  if tg_op = 'DELETE' then
    if old.status = 'aprovado' then raise exception 'Trabalho aprovado não pode ser apagado'; end if;
    return old;
  end if;
  if new.arquivo_caminho is not null and public.loja_do_caminho(new.arquivo_caminho) is distinct from new.loja_id then
    raise exception 'Arquivo de outra loja';
  end if;
  if tg_op = 'INSERT' then
    v_eu := public.meu_irmao_id(new.loja_id);
    if v_eu is null then raise exception 'Você não é irmão desta loja'; end if;
    new.irmao_id := v_eu;
    new.grau := (select grau from public.irmaos where id = v_eu);
    new.status := 'enviado'; new.parecer := null; new.avaliado_por := null; new.avaliado_em := null; new.lido_em_sessao_id := null;
    new.enviado_em := now(); new.atualizado_em := now();
    return new;
  end if;
  new.atualizado_em := now();
  if new.irmao_id is distinct from old.irmao_id or new.grau is distinct from old.grau or new.loja_id is distinct from old.loja_id then
    raise exception 'Autor e grau do trabalho não mudam';
  end if;
  if public.pode_avaliar(old.loja_id, old.grau) then
    if new.status is distinct from old.status then
      new.avaliado_por := auth.uid();
      new.avaliado_em := now();
    end if;
    return new;
  end if;
  -- autor: só reenvia conteúdo (volta para "enviado"), enquanto não aprovado
  -- sem pessoa logada (rotina do servidor) segue como antes; pessoa de outra Loja não passa
  if (auth.uid() is not null and old.irmao_id is distinct from public.meu_irmao_id(old.loja_id)) or old.status = 'aprovado' then
    raise exception 'Sem permissão para alterar este trabalho';
  end if;
  if new.parecer is distinct from old.parecer or new.avaliado_por is distinct from old.avaliado_por
     or new.lido_em_sessao_id is distinct from old.lido_em_sessao_id or new.status not in ('enviado', old.status) then
    raise exception 'Só o Vigilante avalia o trabalho';
  end if;
  new.status := 'enviado';
  new.enviado_em := now();
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.pedir_justificativas(p_loja uuid, p_sessao uuid, p_mensagem text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  s public.sessoes;
  v_id uuid;
begin
  if not (public.tem_permissao(p_loja, 'chancelaria.editar') or public.tem_permissao(p_loja, 'sessoes.convocar')) then
    raise exception 'Sem permissão';
  end if;
  select * into s from public.sessoes where id = p_sessao and loja_id = p_loja;
  if s.id is null then raise exception 'Sessão não encontrada'; end if;
  if s.status <> 'realizada' then raise exception 'Marque a sessão como realizada antes'; end if;
  if not exists (select 1 from public.integracoes_whatsapp where loja_id = p_loja and status = 'conectado') then
    raise exception 'O WhatsApp da loja não está conectado';
  end if;

  insert into public.envios (loja_id, tipo, sessao_id, mensagem, canal) values (p_loja, 'justificativa', p_sessao, trim(p_mensagem), 'whatsapp')
  returning id into v_id;
  insert into public.envio_destinatarios (envio_id, loja_id, irmao_id, telefone, status)
  select v_id, p_loja, i.id, nullif(regexp_replace(coalesce(i.telefone, ''), '\D', '', 'g'), ''),
         case when coalesce(regexp_replace(coalesce(i.telefone, ''), '\D', '', 'g'), '') = '' then 'sem_telefone' else 'pendente' end
  from public.irmaos i
  where i.loja_id = p_loja and i.situacao = 'ativo' and i.grau >= s.grau
    and not exists (select 1 from public.presencas p where p.sessao_id = p_sessao and p.irmao_id = i.id and p.situacao in ('presente', 'justificada'));
  return v_id;
end $function$;
