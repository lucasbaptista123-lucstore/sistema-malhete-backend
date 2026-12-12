-- Quem acompanha cada grau (12/12, pedido do Lucas: "temos que atender todos os ritos").
-- O padrão de todos os ritos é 2º Vigilante com os Aprendizes e 1º Vigilante com os Companheiros, mas isso
-- varia por rito, por Potência e por Loja (no REAA há Lojas em que o 1º Vigilante instrui os Aprendizes).
-- Agora o Venerável (loja.config) escolhe, para a Loja, qual Vigilante acompanha os Aprendizes; o outro fica
-- com os Companheiros. Mestres seguem com o Venerável. Quem avalia trabalhos, propõe temas e recebe avisos
-- já lê loja_cargos.grau_acompanhado (pode_avaliar, aviso_avaliador), então tudo muda junto.
-- O grau acompanhado continua travado na edição comum do cargo: só muda por esta função (flag
-- malhete.vigilancia) ou pelo sistema (trocar_rito volta ao padrão do rito novo).

create or replace function public.validar_loja_cargo() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_padrao text[];
  x text;
begin
  if current_setting('malhete.sistema', true) = 'on' then return coalesce(new, old); end if;
  if tg_op = 'DELETE' then
    if old.rito_cargo_id is not null then raise exception 'Cargos do rito não podem ser apagados'; end if;
    if exists (select 1 from public.mandatos where cargo_id = old.id) then raise exception 'Este cargo já tem mandatos registrados'; end if;
    return old;
  end if;
  new.permissoes := coalesce((select array_agg(distinct p) from unnest(new.permissoes) p), '{}');
  foreach x in array new.permissoes loop
    if not (x = any (private.permissoes_fixas()) or x = any (private.permissoes_ajustaveis())) then
      raise exception 'Permissão desconhecida: %', x;
    end if;
  end loop;
  if new.rito_cargo_id is null then
    v_padrao := '{}';
  else
    select permissoes into v_padrao from public.rito_cargos where id = new.rito_cargo_id;
  end if;
  if tg_op = 'UPDATE' then
    if new.codigo is distinct from old.codigo or new.rito_cargo_id is distinct from old.rito_cargo_id or new.loja_id is distinct from old.loja_id then
      raise exception 'O cargo não pode trocar de código';
    end if;
    if new.grau_acompanhado is distinct from old.grau_acompanhado
       and coalesce(current_setting('malhete.vigilancia', true), '') <> 'on' then
      raise exception 'O grau acompanhado muda em Cargos e permissões, em Quem acompanha cada grau';
    end if;
    v_padrao := old.permissoes;
  end if;
  if private.so_fixas(new.permissoes) <> private.so_fixas(coalesce(v_padrao, '{}')) then
    raise exception 'Movimentar Tesouraria e Tronco, editar Secretaria e Chancelaria, mudar graus e o acesso do Venerável são fixos do cargo (regra do GOB)';
  end if;
  return new;
end $$;

-- p_aprendizes: 'segundo_vigilante' (padrão) ou 'primeiro_vigilante'. O outro Vigilante fica com os Companheiros.
create or replace function public.definir_vigilancia_graus(p_loja uuid, p_aprendizes text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_outro text;
  v_qtd int;
begin
  if not public.tem_permissao(p_loja, 'loja.config') then
    raise exception 'Só o Venerável escolhe quem acompanha cada grau';
  end if;
  if p_aprendizes not in ('primeiro_vigilante', 'segundo_vigilante') then
    raise exception 'Escolha o 1º ou o 2º Vigilante';
  end if;
  v_outro := case p_aprendizes when 'primeiro_vigilante' then 'segundo_vigilante' else 'primeiro_vigilante' end;
  if (select count(*) from public.loja_cargos
       where loja_id = p_loja and codigo in ('primeiro_vigilante', 'segundo_vigilante')
         and 'trabalhos.avaliar' = any (permissoes)) <> 2 then
    raise exception 'A Loja precisa dos dois Vigilantes nos cargos';
  end if;

  perform set_config('malhete.vigilancia', 'on', true);
  update public.loja_cargos
     set grau_acompanhado = case codigo when p_aprendizes then 1 else 2 end
   where loja_id = p_loja and codigo in (p_aprendizes, v_outro)
     and grau_acompanhado is distinct from (case codigo when p_aprendizes then 1 else 2 end);
  get diagnostics v_qtd = row_count;
  perform set_config('malhete.vigilancia', 'off', true);

  if v_qtd > 0 then
    insert into public.audit_log (loja_id, user_id, tabela, acao, registro_id, depois)
    values (p_loja, auth.uid(), 'loja_cargos', 'vigilancia_graus', p_loja,
            jsonb_build_object('aprendizes', p_aprendizes, 'companheiros', v_outro));
  end if;
  return jsonb_build_object('aprendizes', p_aprendizes, 'companheiros', v_outro, 'mudou', v_qtd > 0);
end $$;

revoke execute on function public.definir_vigilancia_graus(uuid, text) from public, anon;
grant execute on function public.definir_vigilancia_graus(uuid, text) to authenticated;
