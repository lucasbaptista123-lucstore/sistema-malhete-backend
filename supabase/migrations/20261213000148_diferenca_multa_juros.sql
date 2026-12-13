-- 0148 (13/12/2026): diferença de multa e juros. Pedido do Lucas: irmão deixa atrasar e depois faz um PIX avulso na
-- chave da Loja só com o valor original (250 em vez de ~283). O pix_irmao achava a conta pelo saldo exato e dava baixa
-- sem olhar o atraso. Agora:
--   * a baixa sai pelo valor pago, e a multa e os juros que faltaram viram uma conta nova "Multa e juros: <conta>",
--     com vencimento em N dias, e o irmão recebe o aviso da divergência com os botões de pagar;
--   * o mesmo vale para a soma de várias contas (rule 3) e para QR feito antes de vencer e pago depois (pix_qr_baixar);
--   * o QR das contas passa a valer só até o último dia sem multa quando a conta ainda não está em atraso.
-- Configuração em tesouraria_config (Tesouraria, Configurações, "Multa e juros"):
--   carencia_dias: dias depois do vencimento sem multa e juros; passada a carência, contam desde o vencimento.
--   diferenca_cobrar, diferenca_prazo_dias, diferenca_com_encargos (a diferença atrasada tem multa e juros próprios),
--   diferenca_avisar_tesoureiro (padrão: não).
-- titulos.sem_encargos: conta que não soma multa nem juros (a diferença, quando a Loja escolhe assim).
-- Teste: supabase/tests/diferenca_multa_juros.sql

alter table public.tesouraria_config
  add column carencia_dias smallint not null default 0 check (carencia_dias between 0 and 30),
  add column diferenca_cobrar boolean not null default true,
  add column diferenca_prazo_dias smallint not null default 5 check (diferenca_prazo_dias between 1 and 30),
  add column diferenca_com_encargos boolean not null default true,
  add column diferenca_avisar_tesoureiro boolean not null default false;

alter table public.titulos
  add column sem_encargos boolean not null default false,
  add column diferenca_de uuid[];
comment on column public.titulos.diferenca_de is 'Contas pagas depois do vencimento sem a multa e os juros que geraram esta diferença (0148).';

alter table public.notificacoes drop constraint notificacoes_tipo_check;
alter table public.notificacoes add constraint notificacoes_tipo_check check (tipo = any (array[
  'cobranca', 'debito', 'baixa', 'trabalho_recebido', 'trabalho_avaliado', 'convite', 'mural', 'tema', 'justificativa',
  'evento', 'documento', 'tronco', 'sessao_aberta', 'prazo_tema', 'tesouraria']));

-- ---------------------------------------------------------------- encargos com carência e conta sem encargos
drop function private.encargos(uuid, numeric, date);

/** Multa + juros de um saldo numa data, pela configuração da Loja. Zero até o fim da carência; depois, desde o vencimento. */
create function private.encargos_em(p_loja uuid, p_saldo numeric, p_vencimento date, p_data date, p_sem boolean default false)
returns numeric language sql stable security definer set search_path = '' as $$
  select case when coalesce(p_sem, false) or p_saldo <= 0 or p_data - p_vencimento <= coalesce(c.carencia_dias, 0) then 0
    else round(p_saldo * coalesce(c.multa_percentual, 0) / 100
               + p_saldo * coalesce(c.juros_mensal, 0) / 100 / 30 * (p_data - p_vencimento), 2) end
  from (select 1) x left join public.tesouraria_config c on c.loja_id = p_loja
$$;

/** Encargos de hoje (data de Brasília). */
create function private.encargos(p_loja uuid, p_saldo numeric, p_vencimento date, p_sem boolean default false)
returns numeric language sql stable security definer set search_path = '' as $$
  select private.encargos_em(p_loja, p_saldo, p_vencimento, private.hoje_sp(), p_sem)
$$;
revoke execute on function private.encargos_em(uuid, numeric, date, date, boolean), private.encargos(uuid, numeric, date, boolean)
  from public, anon, authenticated;

-- ---------------------------------------------------------------- a conta da diferença e o aviso
/**
 * Cria a conta "Multa e juros: ..." do que faltou num pagamento feito depois do vencimento e avisa o irmão (com os
 * botões de pagar) e, se a Loja quiser, o Tesoureiro. Quem chama já está com malhete.sistema ligado.
 * Menos de R$ 1,00 não vira conta (um dia de juros de uma mensalidade).
 */
create function private.cobrar_diferenca(p_loja uuid, p_irmao uuid, p_titulos uuid[], p_dif numeric, p_pago numeric,
                                         p_data date, p_doc text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  c public.tesouraria_config;
  o public.titulos;
  v_id uuid;
  v_nome text;
  v_itens text;
  v_venc date;
  v_sem text := coalesce(current_setting('malhete.sem_avisos', true), 'off');
  v_tes uuid;
  v_tel text;
begin
  p_dif := round(coalesce(p_dif, 0), 2);
  if p_dif < 1 or p_irmao is null then return null; end if;
  select * into c from public.tesouraria_config where loja_id = p_loja;
  if c.loja_id is null or not c.diferenca_cobrar then return null; end if;
  select * into o from public.titulos where id = any (p_titulos) order by vencimento, parcela limit 1;
  select string_agg(format('%s, vencida em %s', descricao, to_char(vencimento, 'DD/MM')), '; ' order by vencimento, parcela)
    into v_itens from public.titulos where id = any (p_titulos);
  v_venc := greatest(p_data, private.hoje_sp()) + c.diferenca_prazo_dias;

  -- o aviso padrão de conta nova dá lugar ao aviso da divergência
  perform set_config('malhete.sem_avisos', 'on', true);
  insert into public.titulos (loja_id, natureza, descricao, categoria_id, centro_custo_id, irmao_id, valor, vencimento,
                              competencia, documento, observacoes, origem, sem_encargos, diferenca_de)
  values (p_loja, 'receber',
          left('Multa e juros: ' || (select string_agg(descricao, ', ' order by vencimento, parcela)
                                      from public.titulos where id = any (p_titulos)), 200),
          o.categoria_id, o.centro_custo_id, p_irmao, p_dif, v_venc, p_data, p_doc,
          format('PIX de %s em %s, depois do vencimento, sem a multa e os juros.', private.moeda(p_pago),
                 to_char(p_data, 'DD/MM/YYYY')),
          'manual', not c.diferenca_com_encargos, p_titulos)
  returning id into v_id;
  perform set_config('malhete.sem_avisos', v_sem, true);
  if v_sem = 'on' then return v_id; end if;

  select nome into v_nome from public.irmaos where id = p_irmao;
  perform private.notificar(p_loja, p_irmao, 'cobranca', v_id, format(
    'Ir∴ %s, recebemos o seu PIX de %s referente a %s. Como o pagamento foi feito depois do vencimento, ficou uma '
    'diferença de %s de multa e juros, conforme as regras da Loja, com vencimento em %s. Toque no botão abaixo para '
    'pagar a diferença. Em caso de dúvida, fale com a Tesouraria.',
    private.primeiro_nome(v_nome), private.moeda(p_pago), v_itens, private.moeda(p_dif), to_char(v_venc, 'DD/MM/YYYY')));
  perform private.notificar_pix(p_loja, p_irmao, 'cobranca', array[v_id]);

  if c.diferenca_avisar_tesoureiro then
    v_tes := private.ocupante_cargo(p_loja, 'tesoureiro');
    if v_tes is not null and v_tes <> p_irmao then
      select nullif(regexp_replace(coalesce(telefone, ''), '\D', '', 'g'), '') into v_tel
      from public.irmaos where id = v_tes and situacao in ('ativo', 'licenciado');
      insert into public.notificacoes (loja_id, irmao_id, tipo, referencia, mensagem, telefone, status)
      values (p_loja, v_tes, 'tesouraria', v_id,
              format('O Ir∴ %s pagou %s de %s depois do vencimento, sem a multa e os juros. A baixa foi feita e a '
                     'diferença de %s virou uma conta com vencimento em %s.',
                     v_nome, private.moeda(p_pago), v_itens, private.moeda(p_dif), to_char(v_venc, 'DD/MM/YYYY')),
              v_tel, case when v_tel is null then 'sem_telefone' else 'pendente' end);
    end if;
  end if;
  return v_id;
end $$;
revoke execute on function private.cobrar_diferenca(uuid, uuid, uuid[], numeric, numeric, date, text)
  from public, anon, authenticated;

-- ---------------------------------------------------------------- PIX na chave (0137 + diferença)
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
  v_cobra_dif boolean := coalesce((select diferenca_cobrar from public.tesouraria_config where loja_id = p_loja), false);
  v_sem text := coalesce(current_setting('malhete.sem_avisos', true), 'off');
  v_irmao uuid;
  v_contrib uuid;
  v_tit uuid;
  v_auto uuid;
  v_acum numeric(12,2) := 0;
  v_ids uuid[] := '{}';
  v_acum_enc numeric(12,2) := 0;
  v_comenc boolean := false;
  v_dif numeric(12,2) := 0;
  r record;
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

  -- 2) uma conta aberta com exatamente esse saldo (a mais antiga)
  select id, valor - valor_pago as saldo, vencimento, sem_encargos into r from public.titulos
  where loja_id = p_loja and irmao_id = v_irmao and natureza = 'receber' and not cancelado and asaas_id is null
    and valor - valor_pago = v_valor
  order by vencimento limit 1;
  if r.id is not null then
    v_dif := private.encargos_em(p_loja, r.saldo, r.vencimento, v_data, r.sem_encargos);
    if v_dif < 1 or not v_cobra_dif then
      -- em dia (ou dentro da carência): vincula e deixa o fluxo normal dar baixa
      perform private.pix_auto_cancelar(v_auto, 'PIX recebido pagou outra conta do irmão');
      perform set_config('malhete.sistema', 'on', true);
      update public.titulos set asaas_id = v_pid where id = r.id;
      return null;   -- o espelhamento normal encontra o título pelo asaas_id e dá baixa (com tarifa, se houver)
    end if;
    -- 0148: pago depois do vencimento só com o valor original: baixa pelo que veio e a multa e os juros viram conta nova
    v_ids := array[r.id];
  else
    -- 2b) uma conta atrasada paga com multa e juros (o QR do irmão já mostra o valor atualizado)
    select id into v_tit from public.titulos
    where loja_id = p_loja and irmao_id = v_irmao and natureza = 'receber' and not cancelado and asaas_id is null
      and valor - valor_pago > 0
      and valor - valor_pago + private.encargos_em(p_loja, valor - valor_pago, vencimento, v_data, sem_encargos) = v_valor
    order by vencimento limit 1;
    if v_tit is not null then
      v_ids := array[v_tit];
      v_comenc := true;
    else
      -- 3) soma das contas abertas mais antigas fecha com o valor (sem ou com encargos)
      for t in select id, valor - valor_pago as saldo,
                      private.encargos_em(p_loja, valor - valor_pago, vencimento, v_data, sem_encargos) as enc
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
      elsif v_cobra_dif and v_acum_enc - v_acum >= 1 then v_dif := v_acum_enc - v_acum;   -- 0148: soma sem os encargos
      end if;
    end if;
  end if;
  if v_dif < 1 then v_dif := 0; end if;

  perform private.pix_auto_cancelar(v_auto, 'PIX recebido pagou outras contas do irmão');
  perform set_config('malhete.sistema', 'on', true);
  -- com diferença, o aviso de "recebemos" vai junto com o da diferença (um só)
  if v_dif > 0 then perform set_config('malhete.sem_avisos', 'on', true); end if;
  for t in select id, valor - valor_pago as saldo, vencimento, sem_encargos from public.titulos where id = any (v_ids) loop
    perform private.quitar_titulo(t.id, v_conta, v_data,
      t.saldo + case when v_comenc then private.encargos_em(p_loja, t.saldo, t.vencimento, v_data, t.sem_encargos) else 0 end, v_pid);
  end loop;
  perform set_config('malhete.sem_avisos', v_sem, true);
  if v_liquido < v_valor then
    insert into public.lancamentos (loja_id, conta_id, categoria_id, tipo, valor, data, competencia, descricao, documento)
    values (p_loja, v_conta, (select id from public.categorias_financeiras where loja_id = p_loja and codigo = 'tarifas'),
            'despesa', v_valor - v_liquido, v_data, v_data, 'Tarifa Asaas: PIX recebido', v_pid);
  end if;
  if v_dif > 0 then
    perform private.cobrar_diferenca(p_loja, v_irmao, v_ids, v_dif, v_valor, v_data, v_pid);
  end if;
  perform set_config('malhete.sistema', 'off', true);
  perform private.auto_conciliar(v_conta, v_pid);
  return format('baixa de %s contas por PIX na chave%s', array_length(v_ids, 1),
                case when v_dif > 0 then ', diferença de multa e juros cobrada' else '' end);
end $function$;

-- ---------------------------------------------------------------- QR das contas (0123 + diferença)
create or replace function private.pix_qr_baixar(p_loja uuid, p_pg jsonb) returns text
language plpgsql security definer set search_path = '' as $$
declare
  q public.pix_qr;
  v_pid text := p_pg->>'id';
  v_valor numeric(12,2) := (p_pg->>'value')::numeric;
  v_liquido numeric(12,2) := coalesce(nullif(p_pg->>'netValue', '')::numeric, (p_pg->>'value')::numeric);
  v_data date := coalesce(nullif(p_pg->>'paymentDate', '')::date, nullif(p_pg->>'clientPaymentDate', '')::date, current_date);
  v_conta uuid := (select conta_id from public.integracoes_asaas where loja_id = p_loja and ativo);
  v_sem text := coalesce(current_setting('malhete.sem_avisos', true), 'off');
  v_dif numeric(12,2) := 0;
  v_ids uuid[];
  v_irmao uuid;
  p record;
  n int := 0;
begin
  select * into q from public.pix_qr where loja_id = p_loja and id = p_pg->>'pixQrCodeId' for update;
  if q.id is null or v_pid is null or v_conta is null then return null; end if;
  if exists (select 1 from public.lancamentos where loja_id = p_loja and documento = v_pid) then return 'qr: já lançado'; end if;
  if v_valor is distinct from q.valor
     or exists (select 1 from jsonb_array_elements(q.partes) e join public.titulos t on t.id = (e->>'titulo')::uuid
                where t.cancelado or t.valor_pago >= t.valor) then
    return null;
  end if;
  -- 0148: QR feito antes da multa (valor sem encargos) e pago depois da carência: a multa e os juros viram conta nova.
  -- QR feito já em atraso vale 7 dias pelo valor do dia (a Loja abre mão dos juros desses dias, como antes).
  if coalesce((select diferenca_cobrar from public.tesouraria_config where loja_id = p_loja), false) then
    select coalesce(sum(greatest(0, s.saldo + private.encargos_em(p_loja, s.saldo, s.vencimento, v_data, s.sem_encargos) - s.val)), 0),
           array_agg(s.tit order by s.vencimento), min(s.irmao_id::text)::uuid
      into v_dif, v_ids, v_irmao
    from (select (e->>'titulo')::uuid as tit, (e->>'valor')::numeric as val, t.valor - t.valor_pago as saldo,
                 t.vencimento, t.sem_encargos, t.irmao_id
          from jsonb_array_elements(q.partes) e join public.titulos t on t.id = (e->>'titulo')::uuid) s
    where s.val <= s.saldo;
    if v_dif < 1 or v_irmao is null then v_dif := 0; end if;
  end if;
  perform set_config('malhete.sistema', 'on', true);
  if v_dif > 0 then perform set_config('malhete.sem_avisos', 'on', true); end if;
  for p in select (e->>'titulo')::uuid as tit, (e->>'valor')::numeric as val from jsonb_array_elements(q.partes) e loop
    perform private.quitar_titulo(p.tit, v_conta, v_data, p.val, v_pid);
    n := n + 1;
  end loop;
  perform set_config('malhete.sem_avisos', v_sem, true);
  if v_liquido < v_valor then
    insert into public.lancamentos (loja_id, conta_id, categoria_id, tipo, valor, data, competencia, descricao, documento)
    values (p_loja, v_conta, (select id from public.categorias_financeiras where loja_id = p_loja and codigo = 'tarifas'),
            'despesa', v_valor - v_liquido, v_data, v_data, 'Tarifa Asaas: PIX pelo QR', v_pid);
  end if;
  if v_dif > 0 then
    perform private.cobrar_diferenca(p_loja, v_irmao, v_ids, v_dif, v_valor, v_data, v_pid);
  end if;
  perform set_config('malhete.sistema', 'off', true);
  update public.pix_qr set pago_em = now(), pagamento_id = v_pid where id = q.id;
  perform private.auto_conciliar(v_conta, v_pid);
  return format('baixa de %s conta(s) pelo QR do Asaas%s', n,
                case when v_dif > 0 then ', diferença de multa e juros cobrada' else '' end);
end $$;
revoke execute on function private.pix_qr_baixar from public, anon, authenticated;

-- ---------------------------------------------------------------- QR: validade até o último dia sem multa
-- valido_ate: conta ainda sem multa (em dia ou na carência) faz o QR valer só até o fim da carência dela; em atraso,
-- os 7 dias de sempre. O chamador usa o menor entre isso e 7 dias.
CREATE OR REPLACE FUNCTION public.pix_qr_titulos_dados(p_loja uuid, p_titulos uuid[])
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  with cfg as (
    select coalesce(c.multa_percentual, 0) + coalesce(c.juros_mensal, 0) > 0 as cobra, coalesce(c.carencia_dias, 0) as car
    from (select 1) x left join public.tesouraria_config c on c.loja_id = p_loja
  ), t as (
    select t.id, t.descricao, t.vencimento, t.parcela, t.sem_encargos, t.valor - t.valor_pago as saldo
    from public.titulos t
    where t.loja_id = p_loja and t.id = any (p_titulos) and t.natureza = 'receber' and not t.cancelado
      and t.valor_pago < t.valor and t.asaas_id is null
  ), p as (
    select id, descricao, vencimento, parcela, sem_encargos,
           round(saldo + case when vencimento < current_date then private.encargos(p_loja, saldo, vencimento, sem_encargos) else 0 end, 2) as valor
    from t
  ), j as (
    select coalesce(jsonb_agg(jsonb_build_object('titulo', id, 'valor', valor) order by vencimento, parcela, id), '[]') as partes,
           coalesce(sum(valor), 0) as total, count(*) as n, min(descricao) as descricao,
           min(vencimento + (select car from cfg)) filter (where not sem_encargos and (select cobra from cfg)
                                                            and vencimento + (select car from cfg) >= private.hoje_sp()) as sem_multa_ate
    from p
  )
  select jsonb_build_object(
    'automatico', exists (select 1 from public.integracoes_asaas a where a.loja_id = p_loja and a.ativo),
    'chave', (select nullif(trim(c.pix_chave), '') from public.tesouraria_config c where c.loja_id = p_loja),
    'partes', j.partes, 'total', j.total,
    'descricao', case when j.n = 1 then left(j.descricao, 100) else j.n || ' contas da Loja' end,
    'valido_ate', least(private.hoje_sp() + 6, coalesce(j.sem_multa_ate, private.hoje_sp() + 6)),
    'reaproveitar', (select q.payload from public.pix_qr q
                     where q.loja_id = p_loja and q.pago_em is null and q.expira_em > now() + interval '10 minutes'
                       and q.expira_em <= (least(private.hoje_sp() + 6, coalesce(j.sem_multa_ate, private.hoje_sp() + 6))
                                           + 1)::timestamp at time zone 'America/Sao_Paulo'
                       and q.partes = j.partes order by q.criado_em desc limit 1))
  from j
$function$;

-- ---------------------------------------------------------------- página do PIX com a validade do QR
drop function public.pix_link_criar(uuid, text, numeric, text);
create function public.pix_link_criar(p_loja uuid, p_codigo text, p_valor numeric, p_descricao text default null,
                                      p_expira timestamptz default null)
returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_token text;
begin
  if coalesce(trim(p_codigo), '') = '' or coalesce(p_valor, 0) <= 0 then return null; end if;
  insert into public.pix_links (loja_id, codigo, valor, descricao, expira_em)
  values (p_loja, trim(p_codigo), round(p_valor, 2), nullif(left(trim(coalesce(p_descricao, '')), 120), ''),
          least(coalesce(p_expira, now() + interval '7 days'), now() + interval '7 days'))
  returning token into v_token;
  return private.link_app('/pix/' || v_token);
end $$;
revoke execute on function public.pix_link_criar(uuid, text, numeric, text, timestamptz) from public, anon, authenticated;
grant execute on function public.pix_link_criar(uuid, text, numeric, text, timestamptz) to service_role;

-- ---------------------------------------------------------------- cobrança no Asaas: a diferença sem encargos vai sem multa e juros
drop function public.asaas_cobrancas_pendentes(uuid);
create function public.asaas_cobrancas_pendentes(p_loja uuid)
 RETURNS TABLE(titulo_id uuid, descricao text, valor numeric, vencimento date, irmao_id uuid, nome text, cpf text, email text,
               telefone text, asaas_cliente_id text, sem_encargos boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select t.id, t.descricao, t.valor - t.valor_pago, t.vencimento, i.id, i.nome, i.cpf, i.email, i.telefone, i.asaas_cliente_id,
         t.sem_encargos
  from public.titulos t
  join public.irmaos i on i.id = t.irmao_id
  join public.integracoes_asaas g on g.loja_id = t.loja_id and g.ativo and g.criar_cobrancas
  where t.loja_id = p_loja and t.natureza = 'receber' and not t.cancelado and t.asaas_id is null
    and t.valor_pago < t.valor and t.vencimento >= current_date - 60
  order by t.vencimento
  limit 300
$function$;
revoke execute on function public.asaas_cobrancas_pendentes(uuid) from public, anon, authenticated;
grant execute on function public.asaas_cobrancas_pendentes(uuid) to service_role;

-- ---------------------------------------------------------------- quem soma encargos respeita a conta sem encargos
CREATE OR REPLACE FUNCTION public.avisar_cobranca(p_titulo uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  t public.titulos;
  v_nome text;
begin
  select * into t from public.titulos where id = p_titulo;
  if t.id is null or not public.tem_permissao(t.loja_id, 'tesouraria.editar') then raise exception 'Sem permissão'; end if;
  if t.irmao_id is null then raise exception 'Esta conta não é de um irmão'; end if;
  if t.asaas_link is null and not private.tem_pix_chave(t.loja_id) then
    raise exception 'Esta conta não tem link de pagamento. Preencha a chave PIX da Loja em Tesouraria, Configurações';
  end if;
  select nome into v_nome from public.irmaos where id = t.irmao_id;
  insert into public.notificacoes (loja_id, irmao_id, tipo, referencia, mensagem, telefone, status)
  select t.loja_id, t.irmao_id, 'cobranca', t.id,
         format('Olá, %s! Sua cobrança de %s (%s) vence em %s. %s', private.primeiro_nome(v_nome), t.descricao,
                private.moeda(t.valor - t.valor_pago + case when t.vencimento < current_date
                              then private.encargos(t.loja_id, t.valor - t.valor_pago, t.vencimento, t.sem_encargos) else 0 end),
                to_char(t.vencimento, 'DD/MM/YYYY'), private.texto_pagar(t.loja_id, t.irmao_id, array[t.id])),
         nullif(regexp_replace(coalesce(i.telefone, ''), '\D', '', 'g'), ''),
         case when nullif(regexp_replace(coalesce(i.telefone, ''), '\D', '', 'g'), '') is null then 'sem_telefone' else 'pendente' end
  from public.irmaos i where i.id = t.irmao_id;
  perform private.notificar_pix(t.loja_id, t.irmao_id, 'cobranca', array[t.id]);
end $function$;

CREATE OR REPLACE FUNCTION public.avisar_mensalidades(p_loja uuid, p_irmaos uuid[], p_mensagem text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  r record;
  n int := 0;
  v_txt text;
  v_tel text;
  v_ids uuid[];
begin
  if not public.tem_permissao(p_loja, 'tesouraria.editar') then raise exception 'Só o Tesoureiro envia avisos de mensalidade'; end if;
  if coalesce(trim(p_mensagem), '') = '' then raise exception 'Escreva a mensagem'; end if;
  for r in
    select i.id, i.nome, i.telefone,
           coalesce(sum(t.valor - t.valor_pago + private.encargos(p_loja, t.valor - t.valor_pago, t.vencimento, t.sem_encargos))
                    filter (where t.valor_pago < t.valor), 0) as aberto,
           count(*) filter (where t.valor_pago < t.valor and t.vencimento < current_date and t.origem = 'mensalidade') as atrasados,
           string_agg(format('• %s: %s%s%s', t.descricao,
                             private.moeda(t.valor - t.valor_pago + private.encargos(p_loja, t.valor - t.valor_pago, t.vencimento, t.sem_encargos)),
                             case when t.vencimento < current_date then ' (vencida em ' || to_char(t.vencimento, 'DD/MM')
                                    || case when private.encargos(p_loja, t.valor - t.valor_pago, t.vencimento, t.sem_encargos) > 0
                                            then ', com multa e juros' else '' end || ')'
                                  else ' (vence ' || to_char(t.vencimento, 'DD/MM') || ')' end,
                             ''),
                      E'\n' order by t.vencimento) filter (where t.valor_pago < t.valor) as itens
    from public.irmaos i
    left join public.titulos t on t.irmao_id = i.id and t.loja_id = p_loja and t.natureza = 'receber' and not t.cancelado
      and coalesce(t.asaas_status, '') not in ('CONFIRMED', 'RECEIVED', 'RECEIVED_IN_CASH')
    where i.loja_id = p_loja and i.id = any (p_irmaos)
    group by i.id, i.nome, i.telefone
  loop
    v_txt := replace(replace(replace(trim(p_mensagem),
               '{nome}', private.primeiro_nome(r.nome)),
               '{valor}', private.moeda(r.aberto)),
               '{meses}', r.atrasados::text);
    v_ids := array(select x.id from public.titulos x where x.irmao_id = r.id and x.loja_id = p_loja and x.natureza = 'receber');
    if r.itens is not null then
      v_txt := v_txt || E'\n\nPendências:\n' || r.itens || E'\n\n' || private.texto_pagar(p_loja, r.id, v_ids);
    end if;
    v_tel := nullif(regexp_replace(coalesce(r.telefone, ''), '\D', '', 'g'), '');
    insert into public.notificacoes (loja_id, irmao_id, tipo, referencia, mensagem, telefone, status)
    values (p_loja, r.id, 'debito', null, v_txt, v_tel, case when v_tel is null then 'sem_telefone' else 'pendente' end);
    perform private.notificar_pix(p_loja, r.id, 'debito', v_ids);
    n := n + 1;
  end loop;
  return n;
end $function$;

CREATE OR REPLACE FUNCTION private.pendencias_irmao(p_irmao uuid, OUT qtd integer, OUT total numeric)
 RETURNS record
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select count(*)::int, coalesce(sum(t.valor - t.valor_pago + private.encargos(t.loja_id, t.valor - t.valor_pago, t.vencimento, t.sem_encargos)), 0)
  from public.titulos t
  where t.irmao_id = p_irmao and t.natureza = 'receber' and not t.cancelado and t.valor_pago < t.valor and t.vencimento < current_date
$function$;

CREATE OR REPLACE FUNCTION private.regua_texto(p_modelo text, p_loja uuid, p_irmao uuid, p_titulos uuid[])
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_nome text;
  v_loja text;
  v_itens text;
  v_total numeric;
  v_venc text;
begin
  select nome into v_nome from public.irmaos where id = p_irmao;
  select trim(nome) || coalesce(' nº ' || numero, '') into v_loja from public.lojas where id = p_loja;
  select string_agg(format('• %s: %s (venc. %s)', t.descricao,
                           private.moeda(t.valor - t.valor_pago + private.encargos(p_loja, t.valor - t.valor_pago, t.vencimento, t.sem_encargos)),
                           to_char(t.vencimento, 'DD/MM')), E'\n' order by t.vencimento),
         sum(t.valor - t.valor_pago + private.encargos(p_loja, t.valor - t.valor_pago, t.vencimento, t.sem_encargos)),
         string_agg(distinct to_char(t.vencimento, 'DD/MM'), ', ')
    into v_itens, v_total, v_venc
  from public.titulos t where t.id = any (p_titulos);
  return replace(replace(replace(replace(replace(replace(replace(p_modelo,
    '{nome}', coalesce(private.primeiro_nome(v_nome), 'irmão')),
    '{irmao}', coalesce(v_nome, '')),
    '{loja}', coalesce(v_loja, '')),
    '{itens}', coalesce(v_itens, '')),
    '{valor}', private.moeda(coalesce(v_total, 0))),
    '{vencimento}', coalesce(v_venc, '')),
    '{link}', private.texto_pagar(p_loja, p_irmao, p_titulos));
end $function$;

CREATE OR REPLACE FUNCTION public.sugestoes_para_lancamento(p_lancamento uuid)
 RETURNS TABLE(titulo_id uuid, descricao text, vencimento date, saldo numeric, pessoa text, exato boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  l public.lancamentos;
  v_nome text;
  v_cliente text;
begin
  select * into l from public.lancamentos where id = p_lancamento;
  if l.id is null or not public.pode_lancar(l.conta_id) then raise exception 'Sem permissão'; end if;
  select private.nome_chave(f.nome), f.asaas_cliente_id into v_nome, v_cliente
    from public.favorecidos f where f.id = l.favorecido_id;
  return query
  with c as (
    select t.*, t.valor - t.valor_pago as s,
           coalesce(i.nome, f.nome) as quem,
           (t.irmao_id = l.irmao_id
            or (t.favorecido_id is not null and t.favorecido_id = l.favorecido_id)
            or (i.id is not null and (i.asaas_cliente_id = v_cliente or private.nome_chave(i.nome) = v_nome))) as mesma
    from public.titulos t
    left join public.irmaos i on i.id = t.irmao_id
    left join public.favorecidos f on f.id = t.favorecido_id
    where t.loja_id = l.loja_id and not t.cancelado and t.valor_pago < t.valor
      and t.id is distinct from l.titulo_id
      and t.natureza = case when l.tipo = 'receita' then 'receber' else 'pagar' end
      and t.vencimento <= l.data + 45
  ), e as (
    select c.*, (c.s = l.valor
                 or (l.tipo = 'receita' and c.vencimento < l.data
                     and c.s + private.encargos(l.loja_id, c.s, c.vencimento, c.sem_encargos) = l.valor)) as ex
    from c
  )
  select e.id, e.descricao, e.vencimento, e.s, e.quem, e.ex
  from e
  order by coalesce(e.mesma, false) desc,
           e.ex desc,
           abs(e.s - l.valor),
           (e.vencimento > l.data),
           case when e.vencimento <= l.data then e.vencimento end,
           e.vencimento
  limit 12;
end $function$;

CREATE OR REPLACE FUNCTION public.whatsapp_pagamento(p_loja uuid, p_telefone text, p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare n public.notificacoes;
begin
  select * into n from public.notificacoes where loja_id = p_loja and token = p_token and botoes is not null;
  if n.id is null or public.tel_chave(p_telefone) is distinct from public.tel_chave(n.telefone) then return null; end if;
  return jsonb_build_object('link', private.link_mensalidades(),
    'tem_acesso', private.irmao_tem_acesso(n.irmao_id),
    'chave', (select nullif(trim(pix_chave), '') from public.tesouraria_config where loja_id = p_loja),
    'titular', (select coalesce(nullif(trim(c.pix_titular), ''), l.nome) from public.lojas l
                left join public.tesouraria_config c on c.loja_id = l.id where l.id = p_loja),
    'cidade', (select cidade from public.lojas where id = p_loja),
    'titulos', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'asaas_id', t.asaas_id, 'pix', t.pix_copia_cola,
                        'descricao', t.descricao, 'valor', t.valor - t.valor_pago,
                        'atualizado', t.valor - t.valor_pago + case when t.vencimento < current_date
                                        then private.encargos(p_loja, t.valor - t.valor_pago, t.vencimento, t.sem_encargos) else 0 end)
                        order by t.vencimento), '[]')
                from public.titulos t where t.id = any (n.titulos) and not t.cancelado and t.valor_pago < t.valor));
end $function$;
