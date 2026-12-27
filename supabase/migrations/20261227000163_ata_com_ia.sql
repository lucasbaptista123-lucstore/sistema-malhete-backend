-- Etapa 1, bloco 8: ata com inteligência artificial. Vem desligada em toda Loja; só loja.config liga.
-- O texto que sai e os nomes trocados por códigos são montados na função ia-ata (_shared/ata_ia.ts).
-- Aqui ficam a opção da Loja, o limite do mês, o registro de uso (sem nenhum trecho da ata) e a gravação das propostas.

alter table public.ata_config
  add column ia_ligada boolean not null default false,
  add column ia_mudada_por uuid,
  add column ia_mudada_em timestamptz;

insert into public.config_plataforma (chave, valor) values ('ia_limite_mes', '30') on conflict (chave) do nothing;

create table public.ia_uso (
  id uuid primary key default gen_random_uuid(),
  loja_id uuid not null references public.lojas(id) on delete cascade,
  ata_id uuid references public.atas(id) on delete set null,
  user_id uuid,
  criado_em timestamptz not null default clock_timestamp(),
  terminado_em timestamptz,
  modelo text not null,
  marca text not null,           -- hash do que saiu; não dá para voltar ao texto
  letras_entrada int,
  letras_saida int,
  tokens_entrada int,
  tokens_saida int,
  -- ok; formato = resposta que não serviu; tempo = passou de 60 s; recusa = o serviço não quis escrever;
  -- servico = fora do ar, chave recusada ou teto atingido (não conta no limite); descartado = a ata foi aprovada no meio
  resultado text not null default 'andamento' check (resultado in ('andamento','ok','formato','tempo','recusa','servico','descartado'))
);
create index ia_uso_loja on public.ia_uso (loja_id, criado_em desc);
create index ia_uso_ata on public.ia_uso (ata_id, criado_em desc);
alter table public.ia_uso enable row level security;
revoke all on public.ia_uso from public, anon, authenticated;

-- quantos pedidos a Loja ainda tem no mês (mês de Brasília)
create or replace function private.ia_restam(p_loja uuid) returns int
language sql stable security definer set search_path to '' as $f$
  select greatest(0, coalesce((select c.valor::int from public.config_plataforma c where c.chave = 'ia_limite_mes' and c.valor ~ '^\d{1,6}$'), 30)
    - (select count(*)::int from public.ia_uso u where u.loja_id = p_loja and u.resultado <> 'servico'
        and u.criado_em >= date_trunc('month', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo'))
$f$;

-- pedido desta ata que ainda está correndo; parado há mais de 2 minutos é considerado morto
create or replace function private.ia_andamento(p_ata uuid) returns public.ia_uso
language sql stable security definer set search_path to '' as $f$
  select u from public.ia_uso u where u.ata_id = p_ata and u.resultado = 'andamento' and u.criado_em > clock_timestamp() - interval '2 minutes' order by u.criado_em desc limit 1
$f$;

-- ---------------------------------------------------------------- opção da Loja
create or replace function public.ata_ia_ligar(p_loja uuid, p_ligada boolean) returns void
language plpgsql security definer set search_path to '' as $f$
begin
  if not coalesce(public.tem_permissao(p_loja, 'loja.config'), false) then raise exception 'Sem permissão'; end if;
  if p_ligada is null then raise exception 'Escolha ligar ou desligar'; end if;
  insert into public.ata_config (loja_id, formato, ia_ligada, ia_mudada_por, ia_mudada_em) values (p_loja, 'corrido', p_ligada, auth.uid(), now())
  on conflict (loja_id) do update set ia_ligada = excluded.ia_ligada, ia_mudada_por = excluded.ia_mudada_por, ia_mudada_em = excluded.ia_mudada_em
    where public.ata_config.ia_ligada is distinct from excluded.ia_ligada;
end $f$;

create or replace function public.ata_ia_estado(p_loja uuid, p_ata uuid default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $f$
declare c public.ata_config; n int; v_edita boolean := coalesce(public.tem_permissao(p_loja, 'secretaria.editar'), false); v_config boolean := coalesce(public.tem_permissao(p_loja, 'loja.config'), false); u public.ia_uso;
begin
  if not (v_edita or v_config or coalesce(public.tem_permissao(p_loja, 'secretaria.ler'), false)) then raise exception 'Sem permissão'; end if;
  select * into c from public.ata_config where loja_id = p_loja;
  n := private.ia_restam(p_loja);
  if p_ata is not null and v_edita then
    select x.* into u from public.ia_uso x where x.ata_id = p_ata and x.loja_id = p_loja order by x.criado_em desc limit 1;
  end if;
  return jsonb_build_object('ligada', coalesce(c.ia_ligada, false), 'em', c.ia_mudada_em,
    'por', (select i.nome from public.irmaos i where i.loja_id = p_loja and i.user_id = c.ia_mudada_por limit 1),
    'pode_ligar', v_config, 'pode_escrever', v_edita,
    'restam', case when n <= 5 then n end,
    'escrevendo', p_ata is not null and v_edita and (private.ia_andamento(p_ata)).id is not null,
    'ultimo', case when u.id is not null then jsonb_build_object('id', u.id, 'resultado', case when u.resultado = 'andamento' and (private.ia_andamento(p_ata)).id is null then 'tempo' else u.resultado end) end);
end $f$;

-- quem chama pode mandar esta ata? (roda com a identidade da pessoa)
create or replace function public.ata_ia_conferir(p_ata uuid) returns void
language plpgsql security definer set search_path to '' as $f$
declare a public.atas := private.ata_para_escrever(p_ata);
begin
  if not coalesce((select c.ia_ligada from public.ata_config c where c.loja_id = a.loja_id), false) then raise exception 'A escrita com inteligência artificial está desligada nesta Loja'; end if;
  if private.ia_restam(a.loja_id) = 0 then raise exception 'A Loja já usou os pedidos deste mês. As frases da Loja continuam valendo.'; end if;
end $f$;

-- ---------------------------------------------------------------- só o servidor (service_role)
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
        union all select md5(private.nome_chave(v.loja_origem)), 'correspondente', min(trim(v.loja_origem)), true from public.visitantes v where v.sessao_id = a.sessao_id and trim(v.loja_origem) <> '' group by private.nome_chave(v.loja_origem)
      ) q where q.nome <> ''), '[]'));
end $f$;

-- abre um pedido. Dois cliques seguidos, ou o mesmo texto que acabou de ser escrito, contam um só.
create or replace function public.ata_ia_comecar(p_ata uuid, p_user uuid, p_marca text, p_modelo text, p_letras int) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare a public.atas; u public.ia_uso;
begin
  select * into a from public.atas where id = p_ata for update;
  if a.id is null or a.status <> 'rascunho' then raise exception 'Ata aprovada não pode ser alterada'; end if;
  perform pg_advisory_xact_lock(hashtextextended('ia_uso:' || a.loja_id::text, 0));  -- o limite do mês é da Loja, não da ata
  if not coalesce((select c.ia_ligada from public.ata_config c where c.loja_id = a.loja_id), false) then raise exception 'A escrita com inteligência artificial está desligada nesta Loja'; end if;
  u := private.ia_andamento(p_ata);
  if u.id is not null then return jsonb_build_object('novo', false, 'situacao', 'andamento'); end if;
  update public.ia_uso set resultado = 'tempo', terminado_em = clock_timestamp() where ata_id = p_ata and resultado = 'andamento';
  select * into u from public.ia_uso where ata_id = p_ata order by criado_em desc limit 1;
  if u.resultado = 'ok' and u.marca = p_marca and u.terminado_em > clock_timestamp() - interval '30 seconds' then return jsonb_build_object('novo', false, 'situacao', 'ok'); end if;
  if private.ia_restam(a.loja_id) = 0 then raise exception 'A Loja já usou os pedidos deste mês. As frases da Loja continuam valendo.'; end if;
  insert into public.ia_uso (loja_id, ata_id, user_id, modelo, marca, letras_entrada) values (a.loja_id, p_ata, p_user, p_modelo, p_marca, p_letras) returning * into u;
  return jsonb_build_object('novo', true, 'uso', u.id);
end $f$;

create or replace function public.ata_ia_terminar(p_uso uuid, p_resultado text, p_letras int default null, p_entrada int default null, p_saida int default null) returns void
language sql security definer set search_path to '' as $f$
  update public.ia_uso set resultado = p_resultado, terminado_em = clock_timestamp(), letras_saida = p_letras, tokens_entrada = p_entrada, tokens_saida = p_saida
  where id = p_uso and resultado = 'andamento'
$f$;

-- p_partes: [{parte, texto, pontos: [texto]}], já com os nomes de volta. O resto da ata sai das frases da Loja.
create or replace function public.ata_ia_gravar(p_uso uuid, p_partes jsonb, p_letras int, p_entrada int, p_saida int) returns text
language plpgsql security definer set search_path to '' as $f$
declare u public.ia_uso; a public.atas; f jsonb; x jsonb; t text;
begin
  select * into u from public.ia_uso where id = p_uso;
  select * into a from public.atas where id = u.ata_id for update;
  select * into u from public.ia_uso where id = p_uso for update;
  if u.id is null or u.resultado <> 'andamento' then return 'tempo'; end if;
  if a.id is null or a.status <> 'rascunho' then
    perform public.ata_ia_terminar(p_uso, 'descartado', p_letras, p_entrada, p_saida);
    return 'descartado';
  end if;
  perform private.ata_garantir_partes(a.id, a.loja_id);
  f := private.ata_montar(a.id)->'fatos';
  -- a hora é a do pedido: anotação mudada enquanto o serviço escrevia aparece como mais nova que o texto
  update public.ata_partes p set proposta = private.ata_frase(a.id, p.parte, true, f), proposta_origem = 'frases', proposta_em = u.criado_em, pontos = '[]', decisoes = '{}' where p.ata_id = a.id;
  for x in select * from jsonb_array_elements(p_partes) loop
    if x->>'parte' in ('abertura', 'encerramento') then continue; end if;
    t := trim(regexp_replace(coalesce(x->>'texto', ''), '\s+', ' ', 'g'));
    update public.ata_partes set
      proposta = case when t = '' then proposta else private.dinheiro_extenso(left(t, 20000)) end,
      proposta_origem = case when t = '' then 'frases' else 'ia' end,
      pontos = coalesce((select jsonb_agg(jsonb_build_object('tipo', 'ia', 'texto', q.v) order by q.o) from (select v, min(o) o from jsonb_array_elements_text(x->'pontos') with ordinality y(v, o) group by v) q), '[]')
    where ata_id = a.id and parte = x->>'parte';
  end loop;
  perform public.ata_ia_terminar(p_uso, 'ok', p_letras, p_entrada, p_saida);
  return 'ok';
end $f$;

-- ---------------------------------------------------------------- quem chama
do $$ declare r record; begin
  for r in select p.oid::regprocedure f, n.nspname, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'private' and p.proname in ('ia_restam', 'ia_andamento'))
       or (n.nspname = 'public' and p.proname in ('ata_ia_ligar','ata_ia_estado','ata_ia_conferir','ata_ia_material','ata_ia_comecar','ata_ia_terminar','ata_ia_gravar'))
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.f);
    if r.proname in ('ata_ia_ligar', 'ata_ia_estado', 'ata_ia_conferir') then execute format('grant execute on function %s to authenticated', r.f);
    elsif r.nspname = 'public' then execute format('grant execute on function %s to service_role', r.f); end if;
  end loop;
end $$;
