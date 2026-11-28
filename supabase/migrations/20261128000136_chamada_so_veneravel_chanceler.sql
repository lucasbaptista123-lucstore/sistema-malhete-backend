-- 28/11: a chamada e o encerramento da sessão são do Chanceler ou do Venerável (regra do Lucas), em qualquer
-- tipo de sessão. Desde 31/10 os Vigilantes faziam a chamada das sessões de estudos, mas só enxergavam a
-- própria resposta da convocação: na de estudos de 27/11 o 2º Vigilante encerrou e todos os confirmados
-- ficaram com falta. E o Venerável não fazia a chamada (chancelaria.editar é exclusiva do Chanceler).
-- Os Vigilantes continuam agendando, convocando, editando e cancelando a sessão de estudos.

-- quem faz a chamada: Chanceler (ou quem tem chancelaria.editar), Venerável e o administrador ativo da Loja
-- (o mesmo "*" que a tela usa)
create or replace function public.pode_fazer_chamada(p_loja uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.tem_permissao(p_loja, 'chancelaria.editar')
    or (private.loja_liberada(p_loja) and (
      private.e_veneravel(p_loja)
      or exists (
        select 1 from public.irmaos i
        where i.loja_id = p_loja and i.user_id = auth.uid() and i.situacao = 'ativo' and private.mfa_ok()
          and private.admin_ativo(p_loja, i.admin_loja, i.admin_implantacao))))
$$;

-- presenças e visitantes: só quem faz a chamada grava (sai a política "estudos" dos Vigilantes)
drop policy if exists estudos on public.presencas;
drop policy if exists chanceler on public.presencas;
create policy chanceler on public.presencas for all to authenticated
  using ((select public.pode_fazer_chamada(presencas.loja_id)))
  with check ((select public.pode_fazer_chamada(presencas.loja_id)));

drop policy if exists estudos on public.visitantes;
drop policy if exists chanceler on public.visitantes;
create policy chanceler on public.visitantes for all to authenticated
  using ((select public.pode_fazer_chamada(visitantes.loja_id)))
  with check ((select public.pode_fazer_chamada(visitantes.loja_id)));

-- respostas da convocação: como antes (no teste chegou a valer uma versão que abria para os Vigilantes)
drop policy if exists le on public.confirmacoes;
create policy le on public.confirmacoes for select to authenticated using (
  irmao_id = (select public.meu_irmao_id(confirmacoes.loja_id))
  or (select public.tem_permissao(confirmacoes.loja_id, 'chancelaria.ler'))
  or (select public.tem_permissao(confirmacoes.loja_id, 'sessoes.convocar'))
);

-- encerrar (ou reabrir) a sessão: só quem faz a chamada; quem só convoca ainda edita e cancela
create or replace function private.sessao_so_quem_encerra()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is not null
     and (new.status = 'realizada') is distinct from (old.status = 'realizada')
     and not public.pode_fazer_chamada(new.loja_id) then
    raise exception 'Só o Venerável ou o Chanceler encerra a sessão.';
  end if;
  return new;
end $$;
drop trigger if exists so_quem_encerra on public.sessoes;
create trigger so_quem_encerra before update of status on public.sessoes
  for each row execute function private.sessao_so_quem_encerra();

-- aviso diário de sessão em aberto: não vai mais aos Vigilantes
create or replace function private.avisos_sessao_aberta()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $$
declare
  r record;
  n int := 0;
begin
  for r in
    with abertas as (
      select s.*, private.hoje_sp() - s.data as dias
      from public.sessoes s
      where s.status = 'agendada' and s.data < private.hoje_sp() and s.data >= private.hoje_sp() - 30
        and coalesce((select a.sessao_aberta from public.avisos_config a where a.loja_id = s.loja_id), true)
    ), quem as (
      -- quem encerra: Chanceler; do 3º dia em diante, também o Venerável (28/11: Vigilante não encerra)
      select distinct on (ab.id, i.id) ab.id as sessao, ab.loja_id, ab.data, ab.tipo, ab.dias, i.id as irmao, i.nome, i.telefone
      from abertas ab
      join public.mandatos m on m.loja_id = ab.loja_id and private.hoje_sp() between m.inicio and m.fim
      join public.loja_cargos c on c.id = m.cargo_id
      join public.irmaos i on i.id = m.irmao_id and i.situacao = 'ativo'
      where c.codigo = 'chanceler'
         or (ab.dias >= 3 and c.codigo = 'veneravel')
    )
    select q.* from quem q
    where not exists (select 1 from public.notificacoes x
                      where x.tipo = 'sessao_aberta' and x.referencia = q.sessao and x.irmao_id = q.irmao
                        and (x.criado_em at time zone 'America/Sao_Paulo')::date = private.hoje_sp())
  loop
    insert into public.notificacoes (loja_id, irmao_id, tipo, referencia, mensagem, telefone, status)
    values (r.loja_id, r.irmao, 'sessao_aberta', r.sessao,
            format('Irmão %s, a %s de %s ainda não foi encerrada%s. Confira a chamada e encerre para lançar a frequência.%s%s',
                   private.primeiro_nome(r.nome),
                   case r.tipo when 'ordinaria' then 'Sessão Ordinária' when 'magna' then 'Sessão Magna'
                               when 'estudos' then 'Sessão de Estudos' else 'sessão' end,
                   to_char(r.data, 'DD/MM'),
                   case when r.dias >= 2 then format(' (já são %s dias)', r.dias) else '' end,
                   E'\n', private.link_app('/app/chancelaria/sessoes/' || r.sessao)),
            nullif(regexp_replace(coalesce(r.telefone, ''), '\D', '', 'g'), ''),
            case when nullif(regexp_replace(coalesce(r.telefone, ''), '\D', '', 'g'), '') is null then 'sem_telefone' else 'pendente' end);
    n := n + 1;
  end loop;
  return n;
end $$

;

-- Vigilantes: só agendam (e cuidam da) sessão de estudos ONLINE; ordinária, magna e estudos presencial são do
-- Chanceler ou do Venerável (Lucas, 28/11). A de estudos de 27/11 tinha sido agendada presencial por um Vigilante.
create or replace function public.pode_gerir_sessao(p_sessao uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((
    select public.tem_permissao(s.loja_id, 'sessoes.convocar')
        or (s.tipo = 'estudos' and s.modalidade = 'online' and public.tem_permissao(s.loja_id, 'sessoes.estudos'))
    from public.sessoes s where s.id = p_sessao), false)
$$;

create or replace function private.sessao_vigilante_so_online()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is not null
     and public.tem_permissao(new.loja_id, 'sessoes.estudos')
     and not public.tem_permissao(new.loja_id, 'sessoes.convocar')
     and not public.pode_fazer_chamada(new.loja_id)
     and (new.tipo <> 'estudos' or new.modalidade is distinct from 'online'
          or (tg_op = 'UPDATE' and (old.tipo <> 'estudos' or old.modalidade is distinct from 'online'))) then
    raise exception 'O Vigilante agenda só sessão de estudos online.';
  end if;
  return new;
end $$;
drop trigger if exists vigilante_so_online on public.sessoes;
create trigger vigilante_so_online before insert or update on public.sessoes
  for each row execute function private.sessao_vigilante_so_online();
