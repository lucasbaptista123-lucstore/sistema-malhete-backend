-- 0137 (05/12/2026): PIX na chave não reconhecido (pedido do Lucas: "problema recorrente, resolver com urgência").
-- 1) O Asaas manda "criada" antes de "recebida". A conta automática ("Cobrança gerada automaticamente a partir de Pix")
--    nascia no 1º aviso e no 2º o pix_irmao desistia porque a conta existia (e o 2º aviso vem sem o cliente): todos os
--    PIX digitados na chave em 40 dias ficaram como "PIX recebido". Agora a conta automática SEM baixa não impede o
--    reconhecimento; quando o PIX é reconhecido (Tronco ou contas do irmão) ela é cancelada e solta o asaas_id.
-- 2) Banco que lê o copia e cola do QR estático do Tronco e manda como PIX na chave (Caixa, caso de 01/12): o
--    pagamento vem sem pixQrCodeId, só com a mensagem "Tronco de Beneficencia". `private.tronco_pela_mensagem` liga à
--    contribuição aguardando do mesmo valor feita até 8 dias antes (QR vale 7): do mesmo irmão; ou a única com esse valor.
--    Ambíguo fica para o Tesoureiro ("É do Tronco").
-- 3) Avisos do mesmo pagamento processados um de cada vez (trava por id do pagamento).
-- Teste: supabase/tests/pix_chave_aviso_criada_antes.sql

create or replace function private.pix_auto_pendente(p_loja uuid, p_pid text) returns uuid
language sql stable security definer set search_path = '' as $$
  select t.id from public.titulos t
  where t.loja_id = p_loja and t.asaas_id = p_pid and t.origem = 'asaas' and t.natureza = 'receber' and not t.cancelado
    and t.valor_pago = 0 and coalesce(t.asaas_forma, 'PIX') = 'PIX'
    and t.descricao ilike 'Cobrança gerada automaticamente a partir de Pix%'
    and not exists (select 1 from public.lancamentos x where x.titulo_id = t.id)
$$;

create or replace function private.pix_auto_cancelar(p_titulo uuid, p_motivo text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_titulo is null then return; end if;
  perform set_config('malhete.sistema', 'on', true);
  update public.titulos set cancelado = true, motivo_cancelamento = p_motivo, asaas_id = null
  where id = p_titulo and not cancelado and valor_pago = 0;
  perform set_config('malhete.sistema', 'off', true);
end $$;

create or replace function private.tronco_pela_mensagem(p_loja uuid, p_evento text, p_pg jsonb, p_cliente jsonb) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_pid text := p_pg->>'id';
  v_valor numeric(12,2) := nullif(p_pg->>'value', '')::numeric;
  v_data date := coalesce(nullif(p_pg->>'paymentDate', '')::date, nullif(p_pg->>'clientPaymentDate', '')::date,
                          nullif(p_pg->>'dateCreated', '')::date, (now() at time zone 'America/Sao_Paulo')::date);
  v_doc text := nullif(regexp_replace(coalesce(p_cliente->>'cpfCnpj', ''), '\D', '', 'g'), '');
  v_auto uuid;
  v_irmao uuid;
  v_contrib uuid;
  n int;
begin
  if v_pid is null or v_valor is null or v_valor <= 0 then return null; end if;
  if coalesce(p_pg->>'externalReference', '') <> '' or coalesce(p_pg->>'pixQrCodeId', '') <> '' then return null; end if;
  if coalesce(p_pg->>'description', '') !~* 'Mensagem: *Tronco de Benef' then return null; end if;
  if not (p_evento in ('PAYMENT_RECEIVED', 'PAYMENT_CONFIRMED')
          or (p_evento = 'VARREDURA' and p_pg->>'status' in ('RECEIVED', 'CONFIRMED'))) then
    return null;
  end if;
  v_auto := private.pix_auto_pendente(p_loja, v_pid);
  if v_auto is null and exists (select 1 from public.titulos where loja_id = p_loja and asaas_id = v_pid) then return null; end if;
  if exists (select 1 from public.lancamentos where loja_id = p_loja and documento = v_pid) then return null; end if;

  select i.id into v_irmao from public.irmaos i
  where i.loja_id = p_loja and ((v_doc is not null and regexp_replace(coalesce(i.cpf, ''), '\D', '', 'g') = v_doc)
                                or i.asaas_cliente_id = coalesce(p_cliente->>'id', p_pg->>'customer'))
  order by (i.situacao = 'ativo') desc limit 1;
  if v_irmao is null and v_auto is not null then
    select irmao_id into v_irmao from public.titulos where id = v_auto;
  end if;

  -- do próprio irmão
  if v_irmao is not null then
    select count(*), min(id::text)::uuid into n, v_contrib from public.tronco_contribuicoes
    where loja_id = p_loja and irmao_id = v_irmao and status in ('aguardando', 'informada') and origem = 'pix_chave'
      and valor = v_valor and (informado_em at time zone 'America/Sao_Paulo')::date between v_data - 8 and v_data;
    if n <> 1 then v_contrib := null; end if;
  end if;
  -- pago de outra conta: a única contribuição aguardando com esse valor
  if v_contrib is null then
    select count(*), min(id::text)::uuid into n, v_contrib from public.tronco_contribuicoes
    where loja_id = p_loja and status in ('aguardando', 'informada') and origem = 'pix_chave'
      and valor = v_valor and (informado_em at time zone 'America/Sao_Paulo')::date between v_data - 8 and v_data;
    if n <> 1 then return null; end if;
  end if;

  perform private.pix_auto_cancelar(v_auto, 'PIX recebido era do Tronco de Beneficência');
  return private.tronco_asaas(p_loja, 'PAYMENT_RECEIVED', p_pg || jsonb_build_object('externalReference', 'tronco:' || v_contrib));
end $$;

revoke all on function private.pix_auto_pendente(uuid, text), private.pix_auto_cancelar(uuid, text),
  private.tronco_pela_mensagem(uuid, text, jsonb, jsonb) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION private.pix_irmao(p_loja uuid, p_evento text, p_pg jsonb, p_cliente jsonb)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_pid text := p_pg->>'id';
  v_valor numeric(12,2) := (p_pg->>'value')::numeric;
  v_liquido numeric(12,2) := coalesce(nullif(p_pg->>'netValue', '')::numeric, (p_pg->>'value')::numeric);
  v_data date := coalesce(nullif(p_pg->>'paymentDate', '')::date, nullif(p_pg->>'clientPaymentDate', '')::date, (now() at time zone 'America/Sao_Paulo')::date);
  v_doc text := nullif(regexp_replace(coalesce(p_cliente->>'cpfCnpj', ''), '\D', '', 'g'), '');
  v_conta uuid := (select conta_id from public.integracoes_asaas where loja_id = p_loja and ativo);
  v_irmao uuid;
  v_contrib uuid;
  v_tit uuid;
  v_auto uuid;
  v_acum numeric(12,2) := 0;
  v_ids uuid[] := '{}';
  v_acum_enc numeric(12,2) := 0;
  v_comenc boolean := false;
  t record;
  n int;
begin
  if v_pid is null or v_conta is null or v_valor is null or v_valor <= 0 then return null; end if;
  if not (p_evento in ('PAYMENT_RECEIVED', 'PAYMENT_CONFIRMED', 'PAYMENT_RECEIVED_IN_CASH')
          or (p_evento = 'VARREDURA' and p_pg->>'status' in ('RECEIVED', 'CONFIRMED', 'RECEIVED_IN_CASH'))) then
    return null;
  end if;
  -- cobrança feita pelo sistema (referência de título ou do Tronco) segue o fluxo normal
  if coalesce(p_pg->>'externalReference', '') <> '' then return null; end if;
  -- conta automática do PIX criada no aviso "criada" (vem antes do "recebida"): ainda dá para reconhecer o pagamento
  v_auto := private.pix_auto_pendente(p_loja, v_pid);
  if v_auto is null and exists (select 1 from public.titulos where loja_id = p_loja and asaas_id = v_pid) then return null; end if;
  -- já tratado (varredura repetida)
  if exists (select 1 from public.lancamentos where loja_id = p_loja and documento = v_pid) then return 'já lançado'; end if;

  -- CPF, código de cliente, e-mail ou nome (único, irmão sem CPF): a mesma identificação das cobranças
  select i.id into v_irmao from public.irmaos i
  where i.loja_id = p_loja and ((v_doc is not null and regexp_replace(coalesce(i.cpf, ''), '\D', '', 'g') = v_doc)
                                or i.asaas_cliente_id = coalesce(p_cliente->>'id', p_pg->>'customer'))
  order by (i.situacao = 'ativo') desc limit 1;
  if v_irmao is null and p_cliente is not null then
    v_irmao := private.irmao_pelo_nome_e_cpf(p_loja, p_cliente);
    if v_irmao is not null and p_cliente->>'id' is not null then
      update public.irmaos set asaas_cliente_id = p_cliente->>'id' where id = v_irmao and asaas_cliente_id is null;
    end if;
  end if;
  -- 2º aviso vem sem o cliente: vale o irmão que a conta automática já reconheceu
  if v_irmao is null and v_auto is not null then
    select irmao_id into v_irmao from public.titulos where id = v_auto;
  end if;
  if v_irmao is null then return null; end if;

  -- 1) Tronco
  select count(*) into n from public.tronco_contribuicoes
  where loja_id = p_loja and irmao_id = v_irmao and status in ('aguardando', 'informada') and origem = 'pix_chave'
    and valor = v_valor and (informado_em at time zone 'America/Sao_Paulo')::date between v_data - 3 and v_data;
  if n = 1 then
    select id into v_contrib from public.tronco_contribuicoes
    where loja_id = p_loja and irmao_id = v_irmao and status in ('aguardando', 'informada') and origem = 'pix_chave'
      and valor = v_valor and (informado_em at time zone 'America/Sao_Paulo')::date between v_data - 3 and v_data;
    perform private.pix_auto_cancelar(v_auto, 'PIX recebido era do Tronco de Beneficência');
    return private.tronco_asaas(p_loja, 'PAYMENT_RECEIVED', p_pg || jsonb_build_object('externalReference', 'tronco:' || v_contrib));
  end if;

  -- 2) uma conta aberta com exatamente esse saldo (a mais antiga): vincula e deixa o fluxo normal dar baixa
  select id into v_tit from public.titulos
  where loja_id = p_loja and irmao_id = v_irmao and natureza = 'receber' and not cancelado and asaas_id is null
    and valor - valor_pago = v_valor
  order by vencimento limit 1;
  if v_tit is not null then
    perform private.pix_auto_cancelar(v_auto, 'PIX recebido pagou outra conta do irmão');
    perform set_config('malhete.sistema', 'on', true);
    update public.titulos set asaas_id = v_pid where id = v_tit;
    return null;   -- o espelhamento normal encontra o título pelo asaas_id e dá baixa (com tarifa, se houver)
  end if;

  -- 2b) uma conta atrasada paga com multa e juros (o QR do irmão já mostra o valor atualizado)
  select id into v_tit from public.titulos
  where loja_id = p_loja and irmao_id = v_irmao and natureza = 'receber' and not cancelado and asaas_id is null
    and valor - valor_pago > 0
    and valor - valor_pago + private.encargos(p_loja, valor - valor_pago, vencimento) = v_valor
  order by vencimento limit 1;
  if v_tit is not null then
    v_ids := array[v_tit];
    v_comenc := true;
  else
    -- 3) soma das contas abertas mais antigas fecha com o valor (sem ou com encargos)
    for t in select id, valor - valor_pago as saldo, private.encargos(p_loja, valor - valor_pago, vencimento) as enc
             from public.titulos
             where loja_id = p_loja and irmao_id = v_irmao and natureza = 'receber' and not cancelado and asaas_id is null
               and valor - valor_pago > 0
             order by vencimento, parcela
    loop
      v_acum := v_acum + t.saldo;
      v_acum_enc := v_acum_enc + t.saldo + t.enc;
      v_ids := v_ids || t.id;
      exit when v_acum >= v_valor or v_acum_enc = v_valor;
    end loop;
    if v_acum_enc = v_valor and v_acum <> v_valor then v_comenc := true;
    elsif v_acum <> v_valor or array_length(v_ids, 1) is null then return null;
    end if;
  end if;
  perform private.pix_auto_cancelar(v_auto, 'PIX recebido pagou outras contas do irmão');
  perform set_config('malhete.sistema', 'on', true);
  for t in select id, valor - valor_pago as saldo, vencimento from public.titulos where id = any (v_ids) loop
    perform private.quitar_titulo(t.id, v_conta, v_data,
      t.saldo + case when v_comenc then private.encargos(p_loja, t.saldo, t.vencimento) else 0 end, v_pid);
  end loop;
  if v_liquido < v_valor then
    insert into public.lancamentos (loja_id, conta_id, categoria_id, tipo, valor, data, competencia, descricao, documento)
    values (p_loja, v_conta, (select id from public.categorias_financeiras where loja_id = p_loja and codigo = 'tarifas'),
            'despesa', v_valor - v_liquido, v_data, v_data, 'Tarifa Asaas: PIX recebido', v_pid);
  end if;
  perform set_config('malhete.sistema', 'off', true);
  perform private.auto_conciliar(v_conta, v_pid);
  return format('baixa de %s contas por PIX na chave', array_length(v_ids, 1));
end $function$;

CREATE OR REPLACE FUNCTION public.asaas_espelhar_pagamento(p_loja uuid, p_evento text, p_pg jsonb, p_cliente jsonb DEFAULT NULL::jsonb)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_conectado date := (select criado_em::date from public.integracoes_asaas where loja_id = p_loja);
  v_quando date := coalesce(nullif(p_pg->>'paymentDate', '')::date, nullif(p_pg->>'clientPaymentDate', '')::date,
                            nullif(p_pg->>'dateCreated', '')::date, current_date);
  v_res text;
begin
  -- avisos do mesmo pagamento chegam juntos ("criada" e "recebida" no mesmo segundo, varredura): um de cada vez
  perform pg_advisory_xact_lock(hashtextextended('asaas:' || coalesce(p_pg->>'id', ''), 0));
  -- histórico (antes da conexão): espelha em silêncio
  if v_conectado is not null and v_quando < v_conectado then
    perform set_config('malhete.sem_avisos', 'on', true);
  end if;
  -- cobrança que o sistema soltou no Asaas para passar ao QR estático: o aviso de "removida" não cancela a conta
  if exists (select 1 from public.asaas_cobrancas_soltas s where s.loja_id = p_loja and s.pagamento_id = p_pg->>'id') then
    perform set_config('malhete.sem_avisos', 'off', true);
    return 'ignorado (cobrança passada para o QR estático)';
  end if;
  -- conta(s) paga(s) pelo QR estático que o sistema pediu ao Asaas: baixa direta nas contas do QR
  if coalesce(p_pg->>'pixQrCodeId', '') <> ''
     and exists (select 1 from public.pix_qr q where q.loja_id = p_loja and q.id = p_pg->>'pixQrCodeId') then
    if p_evento in ('PAYMENT_RECEIVED', 'PAYMENT_CONFIRMED')
       or (p_evento = 'VARREDURA' and p_pg->>'status' in ('RECEIVED', 'CONFIRMED')) then
      v_res := private.pix_qr_baixar(p_loja, p_pg);
    else
      v_res := 'qr: sem mudança';
    end if;
    if v_res is not null then
      perform set_config('malhete.sem_avisos', 'off', true);
      return v_res;
    end if;
  end if;
  -- PIX do Tronco pelo QR estático que o sistema pediu ao Asaas: o pagamento traz o pixQrCodeId do QR
  if coalesce(p_pg->>'externalReference', '') = '' and coalesce(p_pg->>'pixQrCodeId', '') <> '' then
    select 'tronco:' || id into v_res from public.tronco_contribuicoes
    where loja_id = p_loja and asaas_qr_id = p_pg->>'pixQrCodeId' limit 1;
    if v_res is not null then
      p_pg := p_pg || jsonb_build_object('externalReference', v_res);
      v_res := null;
    end if;
  end if;
  -- PIX do Tronco gerado pelo sistema (externalReference tronco:<contribuição>)
  if coalesce(p_pg->>'externalReference', '') like 'tronco:%' then
    v_res := private.tronco_asaas(p_loja, p_evento, p_pg);
    perform set_config('malhete.sem_avisos', 'off', true);
    return v_res;
  end if;
  -- QR do Tronco pago por banco que manda como PIX na chave (sem pixQrCodeId): reconhece pela mensagem do QR
  v_res := private.tronco_pela_mensagem(p_loja, p_evento, p_pg, p_cliente);
  if v_res is not null then
    perform set_config('malhete.sem_avisos', 'off', true);
    return v_res;
  end if;
  -- PIX direto na chave da Loja vindo de um irmão (CPF): Tronco ou baixa das contas abertas dele, sem cobrança e sem taxa
  v_res := private.pix_irmao(p_loja, p_evento, p_pg, p_cliente);
  if v_res is not null then
    perform set_config('malhete.sem_avisos', 'off', true);
    return v_res;
  end if;
  v_res := private.asaas_espelhar_base(p_loja, p_evento, p_pg, p_cliente);
  perform set_config('malhete.sem_avisos', 'off', true);
  return v_res;
end $function$;
