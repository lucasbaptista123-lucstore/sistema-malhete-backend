-- Ata com IA: o número da Loja de visitantes e convidados fica num campo separado e não chegava à função,
-- que por isso não sabia trocá-lo por código. Só muda a lista de Lojas reconhecidas; as permissões continuam (service_role).
create or replace function public.ata_ia_material(p_ata uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $f$
declare a public.atas; l public.lojas; f jsonb; v_partes jsonb; m jsonb;
begin
  select * into a from public.atas where id = p_ata;
  if a.id is null or a.sessao_id is null then raise exception 'Ata sem sessão'; end if;
  select * into l from public.lojas where id = a.loja_id;
  f := private.ata_montar(p_ata)->'fatos';
  m := private.ata_marcador_valores(f, 'palavra', coalesce((select ab.ajustes from public.ata_partes ab where ab.ata_id = p_ata and ab.parte = 'abertura'), '{}')
         || coalesce((select en.ajustes from public.ata_partes en where en.ata_id = p_ata and en.parte = 'encerramento'), '{}'), null);

  select jsonb_agg(jsonb_build_object('parte', x.parte, 'titulo', x.titulo, 'anotacao', x.anotacao, 'modelo', x.modelo, 'itens', x.itens, 'pranchas', x.pranchas) order by x.ordem) into v_partes from (
    select pl.parte, pl.titulo, pl.ordem, trim(coalesce(p.anotacao, '')) as anotacao,
      coalesce((select mo.texto from public.ata_modelos mo where mo.loja_id = a.loja_id and mo.parte = pl.parte), pl.padrao) as modelo,
      case pl.parte
        when 'ata_anterior' then (select coalesce(jsonb_agg('Ata aprovada: ' || v), '[]') from jsonb_array_elements_text(f->'atas') v)
        when 'ordem_do_dia' then (select coalesce(jsonb_agg('Item da pauta: ' || v), '[]') from jsonb_array_elements_text(f->'pauta') v)
        when 'estudos' then (select coalesce(jsonb_agg('Trabalho “' || (v->>'titulo') || '”, apresentado pelo irmão ' || (v->>'irmao')), '[]') from jsonb_array_elements(f->'trabalhos') v)
        when 'tronco' then case when f->>'tronco' is null then '[]'::jsonb else jsonb_build_array('Valor recolhido: ' || private.moeda((f->>'tronco')::numeric)) end
        else '[]'::jsonb end as itens,
      case when pl.parte = 'expediente' then f->'pranchas' else '[]'::jsonb end as pranchas
    from private.ata_lista_partes() pl left join public.ata_partes p on p.ata_id = p_ata and p.parte = pl.parte
    where pl.parte not in ('abertura', 'encerramento') and not coalesce(p.nao_houve, false)) x
  where x.anotacao <> '' or jsonb_array_length(x.itens) > 0 or jsonb_array_length(x.pranchas) > 0;

  return jsonb_build_object(
    'loja', jsonb_build_object('nome', trim(l.nome), 'numero', nullif(trim(l.numero::text), ''), 'cidade', nullif(trim(l.cidade), '')),
    'sessao', jsonb_build_object('data', f->>'data', 'hora', f->>'hora', 'tipo', f->>'tipo', 'grau', f->>'grau', 'tronco', f->'tronco'),
    'marcadores', m - array['anotacao'],
    'partes', coalesce(v_partes, '[]'),
    -- só o número: serve para tirar do texto, nunca para mandar
    'cims', coalesce((select jsonb_agg(distinct c) from (
        select i.cim::text c from public.irmaos i where i.loja_id = a.loja_id
        union all select v.cim::text from public.visitantes v where v.loja_id = a.loja_id
        union all select k.cim::text from public.convidados k where k.loja_id = a.loja_id) q where trim(c) <> ''), '[]'),
    -- so_completo: gente de outras sessões e correspondentes, reconhecidos só pelo nome inteiro
    'pessoas', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'tipo', q.tipo, 'nome', q.nome, 'so_completo', q.so) order by q.id) from (
        select i.id::text, 'irmao' tipo, trim(i.nome) nome, false so from public.irmaos i where i.loja_id = a.loja_id
        union all select fa.id::text, 'familiar', trim(fa.nome), false from public.familiares fa where fa.loja_id = a.loja_id
        union all select v.id::text, 'visitante', trim(v.nome), false from public.visitantes v where v.sessao_id = a.sessao_id
        union all select k.id::text, 'convidado', trim(k.nome), not exists (select 1 from public.sessao_convidados sc where sc.convidado_id = k.id and sc.sessao_id = a.sessao_id) from public.convidados k where k.loja_id = a.loja_id
        union all select pr.id::text, 'candidato', trim(pr.nome), false from public.processos pr where pr.loja_id = a.loja_id
        union all select distinct on (private.nome_chave(v.nome)) v.id::text, 'visitante', trim(v.nome), true from public.visitantes v where v.loja_id = a.loja_id and v.sessao_id <> a.sessao_id
        union all select md5(private.nome_chave(e.correspondente)), 'correspondente', min(trim(e.correspondente)), true from public.expediente e where e.loja_id = a.loja_id and trim(e.correspondente) <> '' group by private.nome_chave(e.correspondente)
        -- a Loja de quem visita ou é convidado, com o número que fica num campo separado do cadastro
        union all select md5('loja ' || private.nome_chave(o.nome)), 'correspondente', min(o.nome), true from (
          select case when x.nome = '' then 'Loja' when x.nome ~* '^(a\W*r\W*l\W*s\M|augusta|respeit|benem|loj|grande|pot[eê]ncia)' then x.nome else 'Loja ' || x.nome end
            || case when x.numero = '' or x.nome ~ ('(^|\D)' || x.numero || '\D*$') then '' else ' nº ' || x.numero end as nome
          from (select trim(coalesce(v.loja_origem, '')) nome, regexp_replace(coalesce(v.numero_loja, ''), '\D', '', 'g') numero from public.visitantes v where v.loja_id = a.loja_id
                union select trim(coalesce(k.loja_origem, '')), regexp_replace(coalesce(k.numero_loja, ''), '\D', '', 'g') from public.convidados k where k.loja_id = a.loja_id) x
          where x.nome <> '' or x.numero <> '') o group by private.nome_chave(o.nome)
      ) q where q.nome <> ''), '[]'));
end $f$;

revoke all on function public.ata_ia_material(uuid) from public, anon, authenticated;
grant execute on function public.ata_ia_material(uuid) to service_role;
