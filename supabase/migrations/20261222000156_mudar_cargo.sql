-- Sistema Malhete: troca de cargo de quem já ocupa outro (22/12).
-- Antes, validar_mandato recusava ("Um irmão não pode ter dois cargos") tanto na escolha direta quanto na Substituição,
-- e nada tirava o irmão do cargo antigo. Agora mudar_cargo faz tudo numa transação, com data e motivo, e a pessoa
-- escolhe: deixar o antigo, acumular ou trocar de lugar com o ocupante. Sem escolha, dois cargos continuam recusados.

create or replace function public.validar_mandato() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_cargo text;
  v_irmao text;
begin
  -- encurtar um mandato (saída, situação do irmão) nunca cria conflito novo; sem isto, quem acumula não conseguiria sair
  if tg_op = 'UPDATE' and new.irmao_id = old.irmao_id and new.cargo_id = old.cargo_id
     and new.inicio >= old.inicio and new.fim <= old.fim then
    return new;
  end if;
  if coalesce(current_setting('malhete.acumula', true), '') <> 'on' then
    select c.nome into v_cargo
    from public.mandatos m join public.loja_cargos c on c.id = m.cargo_id
    where m.irmao_id = new.irmao_id and m.id <> new.id
      and daterange(m.inicio, m.fim, '[]') && daterange(new.inicio, new.fim, '[]')
    limit 1;
    if v_cargo is not null then
      raise exception 'Este irmão já ocupa o cargo de % nesse período. Escolha se ele deixa esse cargo ou acumula os dois.', v_cargo;
    end if;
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

-- Encerra na véspera; se o mandato nem começou até a data, só sai se ainda for correção (não travado).
create or replace function private.encerrar_mandato(m public.mandatos, p_data date) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_data > m.inicio then
    update public.mandatos set fim = p_data - 1 where id = m.id;
  elsif not private.mandato_travado(m) then
    delete from public.mandatos where id = m.id;
  else
    raise exception 'A data precisa ser depois de %, quando o cargo de % começou.', to_char(m.inicio, 'DD/MM/YYYY'),
      (select nome from public.loja_cargos where id = m.cargo_id);
  end if;
end $$;
revoke execute on function private.encerrar_mandato(public.mandatos, date) from public, anon, authenticated;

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
  if p_outros is not null and p_outros not in ('deixar', 'acumular', 'trocar') then raise exception 'Escolha inválida'; end if;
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
  if v_n > 0 and p_outros is null then
    raise exception 'Este irmão já ocupa outro cargo. Escolha se ele deixa esse cargo ou acumula os dois.';
  end if;
  if p_outros = 'trocar' then
    if v_atual.id is null then raise exception 'O cargo está vago: não há com quem trocar'; end if;
    if v_n <> 1 then raise exception 'A troca entre dois irmãos só vale quando ele tem um único cargo'; end if;
    if not exists (select 1 from public.irmaos where id = v_atual.irmao_id and situacao = 'ativo') then
      raise exception 'O irmão que está no cargo não está ativo e não pode assumir outro';
    end if;
  end if;

  perform set_config('malhete.sistema', 'on', true);
  perform set_config('malhete.acumula', 'on', true);
  if v_atual.id is not null then perform private.encerrar_mandato(v_atual, p_data); end if;
  if v_n > 0 and p_outros in ('deixar', 'trocar') then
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
  perform set_config('malhete.acumula', 'off', true);
  perform set_config('malhete.sistema', 'off', true);

  insert into public.audit_log (loja_id, user_id, tabela, registro_id, acao, antes, depois)
  values (g.loja_id, auth.uid(), 'mandatos', coalesce(v_novo, v_atual.id), 'mudanca_cargo', jsonb_build_object('mandatos', v_antes),
          jsonb_build_object('novo_mandato', v_novo, 'cargo_id', p_cargo, 'irmao_id', p_irmao, 'data', p_data,
                             'cargo_antigo', p_outros, 'motivo', trim(p_motivo)));
  return v_novo;
end $$;
revoke execute on function public.mudar_cargo(uuid, uuid, uuid, date, text, text) from public, anon;
grant execute on function public.mudar_cargo(uuid, uuid, uuid, date, text, text) to authenticated;
