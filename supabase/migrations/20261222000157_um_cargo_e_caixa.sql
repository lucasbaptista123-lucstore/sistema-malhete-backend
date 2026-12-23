-- Sistema Malhete, 22/12, decisões do Lucas:
-- 1. Um irmão não ocupa dois cargos: ao assumir um, sai do outro (acaba o "acumular" da 0156). Continua a troca entre dois irmãos.
-- 2. Pagamento de auxílio só com o caixa escolhido por quem paga (antes, sem escolha, saía do Tronco).

create or replace function public.validar_mandato() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_cargo text;
  v_irmao text;
begin
  -- encurtar um mandato (saída, situação do irmão) nunca cria conflito novo; sem isto, quem já tinha dois cargos não conseguiria sair
  if tg_op = 'UPDATE' and new.irmao_id = old.irmao_id and new.cargo_id = old.cargo_id
     and new.inicio >= old.inicio and new.fim <= old.fim then
    return new;
  end if;
  select c.nome into v_cargo
  from public.mandatos m join public.loja_cargos c on c.id = m.cargo_id
  where m.irmao_id = new.irmao_id and m.id <> new.id
    and daterange(m.inicio, m.fim, '[]') && daterange(new.inicio, new.fim, '[]')
  limit 1;
  if v_cargo is not null then
    raise exception 'Este irmão já ocupa o cargo de % nesse período. Para assumir outro, ele precisa sair desse.', v_cargo;
  end if;
  select i.nome into v_irmao
  from public.mandatos m join public.irmaos i on i.id = m.irmao_id
  where m.cargo_id = new.cargo_id and m.id <> new.id
    and daterange(m.inicio, m.fim, '[]') && daterange(new.inicio, new.fim, '[]')
  limit 1;
  if v_irmao is not null then
    raise exception 'Esse cargo já está com o irmão % nesse período.', v_irmao;
  end if;
  return new;
end $$;

create or replace function public.mudar_cargo(
  p_gestao uuid, p_cargo uuid, p_irmao uuid, p_data date, p_motivo text, p_outros text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  g public.gestoes;
  v_atual public.mandatos;
  v_outro public.mandatos;
  v_antes jsonb;
  v_n int := 0;
  v_fim date;
  v_novo uuid;
begin
  select * into g from public.gestoes where id = p_gestao;
  if g.id is null or not public.tem_permissao(g.loja_id, 'cargos.editar') then
    raise exception 'Sem permissão para alterar cargos';
  end if;
  -- uma troca por vez na Loja
  perform pg_advisory_xact_lock(hashtextextended('mudar_cargo:' || g.loja_id::text, 0));
  if not exists (select 1 from public.loja_cargos where id = p_cargo and loja_id = g.loja_id) then
    raise exception 'Cargo inválido';
  end if;
  if length(trim(coalesce(p_motivo, ''))) < 5 then raise exception 'Informe o motivo da troca'; end if;
  if p_data is null or p_data < g.inicio or p_data > g.fim then
    raise exception 'A data precisa ficar dentro da gestão, de % a %.', to_char(g.inicio, 'DD/MM/YYYY'), to_char(g.fim, 'DD/MM/YYYY');
  end if;
  if p_outros = 'acumular' then raise exception 'Um irmão não pode ocupar dois cargos'; end if;
  if p_outros is not null and p_outros not in ('deixar', 'trocar') then raise exception 'Escolha inválida'; end if;
  if p_irmao is not null and not exists (
       select 1 from public.irmaos where id = p_irmao and loja_id = g.loja_id and situacao = 'ativo') then
    raise exception 'Só um irmão ativo da Loja pode assumir cargo';
  end if;

  select * into v_atual from public.mandatos
   where cargo_id = p_cargo and p_data between inicio and fim order by inicio desc limit 1;
  if p_irmao is null and v_atual.id is null then raise exception 'O cargo já está vago nessa data'; end if;
  if v_atual.irmao_id = p_irmao then raise exception 'Este irmão já ocupa esse cargo'; end if;
  -- vai até o fim do mandato que substitui; em cargo vago, até o próximo mandato já marcado ou o fim da gestão
  v_fim := coalesce(v_atual.fim, least(g.fim, (select min(inicio) - 1 from public.mandatos where cargo_id = p_cargo and inicio > p_data)));

  select coalesce(jsonb_agg(to_jsonb(m)), '[]'::jsonb), count(*) filter (where m.irmao_id = p_irmao and m.cargo_id <> p_cargo)
    into v_antes, v_n
    from public.mandatos m
   where m.id = v_atual.id
      or (m.irmao_id = p_irmao and m.cargo_id <> p_cargo and daterange(m.inicio, m.fim, '[]') && daterange(p_data, v_fim, '[]'));
  if p_outros = 'trocar' then
    if v_atual.id is null then raise exception 'O cargo está vago: não há com quem trocar'; end if;
    if v_n <> 1 then raise exception 'A troca entre dois irmãos só vale quando ele tem um único cargo'; end if;
    if not exists (select 1 from public.irmaos where id = v_atual.irmao_id and situacao = 'ativo') then
      raise exception 'O irmão que está no cargo não está ativo e não pode assumir outro';
    end if;
  end if;

  perform set_config('malhete.sistema', 'on', true);
  if v_atual.id is not null then perform private.encerrar_mandato(v_atual, p_data); end if;
  if v_n > 0 then -- quem assume um cargo sai do outro
    for v_outro in
      select * from public.mandatos m
       where m.irmao_id = p_irmao and m.cargo_id <> p_cargo and daterange(m.inicio, m.fim, '[]') && daterange(p_data, v_fim, '[]')
    loop
      perform private.encerrar_mandato(v_outro, p_data);
      if p_outros = 'trocar' then
        insert into public.mandatos (loja_id, gestao_id, irmao_id, cargo_id, inicio, fim)
        values (g.loja_id, v_outro.gestao_id, v_atual.irmao_id, v_outro.cargo_id, greatest(p_data, v_outro.inicio), v_outro.fim);
      end if;
    end loop;
  end if;
  if p_irmao is not null then
    insert into public.mandatos (loja_id, gestao_id, irmao_id, cargo_id, inicio, fim)
    values (g.loja_id, g.id, p_irmao, p_cargo, p_data, v_fim)
    returning id into v_novo;
  end if;
  perform set_config('malhete.sistema', 'off', true);

  insert into public.audit_log (loja_id, user_id, tabela, registro_id, acao, antes, depois)
  values (g.loja_id, auth.uid(), 'mandatos', coalesce(v_novo, v_atual.id), 'mudanca_cargo', jsonb_build_object('mandatos', v_antes),
          jsonb_build_object('novo_mandato', v_novo, 'cargo_id', p_cargo, 'irmao_id', p_irmao, 'data', p_data,
                             'cargo_antigo', case when v_n > 0 then coalesce(p_outros, 'deixar') end, 'motivo', trim(p_motivo)));
  return v_novo;
end $$;

CREATE OR REPLACE FUNCTION public.decidir_auxilio(p_auxilio uuid, p_pagar boolean, p_conta uuid DEFAULT NULL::uuid, p_data date DEFAULT CURRENT_DATE, p_observacao text DEFAULT NULL::text, p_lancamento uuid DEFAULT NULL::uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  a public.auxilios;
  v_conta uuid;
  v_cat uuid;
  v_lanc uuid;
begin
  select * into a from public.auxilios where id = p_auxilio for update;
  if a.id is null or not public.tem_permissao(a.loja_id, 'tronco.editar') then raise exception 'Só o Tesoureiro paga auxílios do Tronco'; end if;
  if a.status <> 'solicitado' then raise exception 'Este pedido já foi decidido'; end if;
  if p_pagar and p_lancamento is not null then
    -- já pago (ex.: PIX feito no app do Asaas): usa a saída que existe, sem lançar outra
    if not private.auxilio_saida_valida(a, p_lancamento) then
      raise exception 'Esta saída não serve: precisa ter o mesmo valor do auxílio e não estar ligada a outra conta';
    end if;
    if not public.pode_lancar((select conta_id from public.lancamentos where id = p_lancamento)) then
      raise exception 'Sem permissão nessa conta';
    end if;
    perform private.auxilio_classificar(a.loja_id, p_lancamento);
    v_lanc := p_lancamento;
  elsif p_pagar then
    -- quem paga diz de qual caixa sai: o servidor não escolhe por ele
    if p_conta is null then raise exception 'Escolha de qual caixa sai o pagamento'; end if;
    select id into v_conta from public.contas_financeiras where id = p_conta and loja_id = a.loja_id and ativa;
    if v_conta is null or not public.pode_lancar(v_conta) then raise exception 'Conta inválida para o pagamento'; end if;
    select id into v_cat from public.categorias_financeiras where loja_id = a.loja_id and codigo = 'beneficencia';
    insert into public.lancamentos (loja_id, conta_id, categoria_id, tipo, valor, data, descricao)
    values (a.loja_id, v_conta, v_cat, 'despesa', a.valor, coalesce(p_data, current_date),
            'Auxílio (Hospitalaria): ' || a.beneficiario)
    returning id into v_lanc;
  end if;
  update public.auxilios
  set status = case when p_pagar then 'pago' else 'recusado' end, decidido_por = auth.uid(), decidido_em = now(),
      observacao = nullif(trim(p_observacao), ''), lancamento_id = v_lanc
  where id = a.id;
  if a.assistido_id is not null and p_pagar then
    insert into public.assistidos_registros (loja_id, assistido_id, data, tipo, anotacao)
    values (a.loja_id, a.assistido_id, coalesce(p_data, current_date), 'auxilio',
            format('Auxílio de %s pago pelo Tronco: %s', private.moeda(a.valor), a.motivo));
  end if;
end $function$;
