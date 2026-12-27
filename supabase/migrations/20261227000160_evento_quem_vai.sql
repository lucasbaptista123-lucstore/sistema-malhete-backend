-- Sistema Malhete, 27/12, etapa 1 bloco 5: quem vai ao evento, para todos os irmãos que podem ver o evento.
-- Só quem confirmou. Quem não vai e a arrecadação prevista continuam em evento_lista, só para quem organiza.

create function public.evento_quem_vai(p_evento uuid)
returns table (nome text, foto_caminho text, acompanhantes smallint)
language plpgsql stable security definer set search_path = '' as $$
declare
  e public.eventos;
begin
  select * into e from public.eventos where id = p_evento;
  if e.id is null or public.meu_irmao_id(e.loja_id) is null
     or not (public.pode_ver_grau(e.loja_id, e.grau_minimo) or public.organiza_eventos(e.loja_id)) then
    raise exception 'Evento não encontrado';
  end if;
  return query
    select i.nome, i.foto_caminho, r.acompanhantes
    from public.evento_respostas r join public.irmaos i on i.id = r.irmao_id
    where r.evento_id = e.id and r.vai
    order by i.nome;
end $$;

-- contagem de vários eventos de uma vez, para a linha "9 irmãos confirmados, com 4 acompanhantes"
create function public.eventos_confirmados(p_loja uuid, p_eventos uuid[])
returns table (evento_id uuid, confirmados integer, acompanhantes integer)
language sql stable security definer set search_path = '' as $$
  select e.id, count(r.irmao_id)::int, coalesce(sum(r.acompanhantes), 0)::int
  from public.eventos e left join public.evento_respostas r on r.evento_id = e.id and r.vai
  where e.loja_id = p_loja and e.id = any (p_eventos) and public.meu_irmao_id(p_loja) is not null
    and (public.pode_ver_grau(e.loja_id, e.grau_minimo) or public.organiza_eventos(e.loja_id))
  group by e.id
$$;

revoke all on function public.evento_quem_vai(uuid) from public, anon;
revoke all on function public.eventos_confirmados(uuid, uuid[]) from public, anon;
grant execute on function public.evento_quem_vai(uuid) to authenticated;
grant execute on function public.eventos_confirmados(uuid, uuid[]) to authenticated;
