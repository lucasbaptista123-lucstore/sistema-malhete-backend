-- Etapa 1, bloco 7: ata por partes. O Secretário anota cada parte, confere o texto novo ao lado do
-- que já havia e salva a ata num texto corrido. Nada sai do Malhete. A ata pronta continua em atas.texto.
-- ata_rascunho devolve o mesmo texto de antes: a montagem dela passou para private.ata_montar.

-- ---------------------------------------------------------------- tabelas (sem política: só pelas funções)
create table public.ata_partes (
  ata_id uuid not null references public.atas(id) on delete cascade,
  loja_id uuid not null references public.lojas(id) on delete cascade,
  parte text not null check (parte in ('abertura','ata_anterior','expediente','ordem_do_dia','estudos','tronco','palavra','conclusoes','encerramento')),
  ordem smallint not null,
  anotacao text not null default '' check (length(anotacao) <= 4000),
  anotado_por uuid,
  anotado_em timestamptz,
  nao_houve boolean not null default false,
  ajustes jsonb not null default '{}',   -- hora do encerramento, quem presidiu, quem secretariou
  decisoes jsonb not null default '{}',  -- respostas às conferências (valor escolhido, nomes que ficam)
  pontos jsonb not null default '[]',    -- pontos a conferir gravados por quem escreveu (bloco 8)
  proposta text,
  proposta_origem text check (proposta_origem in ('frases','ia')),
  proposta_em timestamptz,
  pedido_em timestamptz,
  pedido_por uuid,
  respondido_em timestamptz,
  primary key (ata_id, parte)
);
create index ata_partes_loja on public.ata_partes (loja_id) where pedido_em is not null and respondido_em is null;

create table public.ata_modelos (
  loja_id uuid not null references public.lojas(id) on delete cascade,
  parte text not null,
  texto text not null check (length(texto) between 1 and 2000),
  atualizado_por uuid,
  atualizado_em timestamptz not null default now(),
  primary key (loja_id, parte)
);

create table public.ata_config (
  loja_id uuid primary key references public.lojas(id) on delete cascade,
  formato text not null default 'corrido' check (formato in ('corrido','paragrafos'))
);

-- o último texto que o sistema juntou (para saber se alguém mexeu à mão) e as versões trocadas
create table public.ata_montagens (
  ata_id uuid primary key references public.atas(id) on delete cascade,
  loja_id uuid not null references public.lojas(id) on delete cascade,
  marca text not null,
  salvo_em timestamptz not null default now()
);
create table public.ata_versoes (
  id uuid primary key default gen_random_uuid(),
  ata_id uuid not null references public.atas(id) on delete cascade,
  loja_id uuid not null references public.lojas(id) on delete cascade,
  texto text not null,
  criado_por uuid,
  criado_em timestamptz not null default clock_timestamp()
);
create index ata_versoes_ata on public.ata_versoes (ata_id, criado_em desc);

alter table public.ata_partes enable row level security;
alter table public.ata_modelos enable row level security;
alter table public.ata_config enable row level security;
alter table public.ata_montagens enable row level security;
alter table public.ata_versoes enable row level security;
revoke all on public.ata_partes, public.ata_modelos, public.ata_config, public.ata_montagens, public.ata_versoes from public, anon, authenticated;

-- ---------------------------------------------------------------- números, dinheiro e hora por extenso
create or replace function private.ate999(n int, fem boolean default false) returns text
language plpgsql immutable set search_path to '' as $f$
declare
  un text[] := array['um','dois','três','quatro','cinco','seis','sete','oito','nove','dez','onze','doze','treze','quatorze','quinze','dezesseis','dezessete','dezoito','dezenove'];
  dez text[] := array['','vinte','trinta','quarenta','cinquenta','sessenta','setenta','oitenta','noventa'];
  cem text[] := array['cento','duzentos','trezentos','quatrocentos','quinhentos','seiscentos','setecentos','oitocentos','novecentos'];
  c int := n / 100; r int := n % 100; p text[] := '{}';
begin
  if n = 100 then return 'cem'; end if;
  if fem then un[1] := 'uma'; un[2] := 'duas'; end if;
  if c > 0 then p := p || case when fem and c > 1 then regexp_replace(cem[c], 'os$', 'as') else cem[c] end; end if;
  if r between 1 and 19 then p := p || un[r];
  elsif r >= 20 then
    p := p || dez[r / 10];
    if r % 10 > 0 then p := p || un[r % 10]; end if;
  end if;
  return array_to_string(p, ' e ');
end $f$;

-- igual, letra por letra, a extenso() do app (lib/extenso.ts), que o recibo usa
create or replace function private.numero_extenso(p int, fem boolean default false) returns text
language plpgsql immutable set search_path to '' as $f$
declare mi int := p / 1000000; mil int := (p % 1000000) / 1000; resto int := p % 1000; t text := '';
begin
  if p = 0 then return 'zero'; end if;
  if mi > 0 then t := private.ate999(mi) || case when mi = 1 then ' milhão' else ' milhões' end; end if;
  if mil > 0 then
    t := t || case when t = '' then '' when mil < 100 or mil % 100 = 0 then ' e ' else ' ' end
           || case when mil = 1 then 'mil' else private.ate999(mil, fem) || ' mil' end;
  end if;
  if resto > 0 then
    t := t || case when t = '' then '' when resto < 100 or resto % 100 = 0 then ' e ' else ' ' end || private.ate999(resto, fem);
  end if;
  return t;
end $f$;

create or replace function private.extenso(v numeric) returns text
language plpgsql immutable set search_path to '' as $f$
declare x numeric := round(v, 2); reais int; cent int; t text := '';
begin
  if x is null or x < 0 or x >= 1000000000 then return null; end if;
  reais := floor(x)::int; cent := ((x - reais) * 100)::int;
  if reais > 0 then
    t := private.numero_extenso(reais) || case when reais % 1000000 = 0 then ' de reais' when reais = 1 then ' real' else ' reais' end;
  end if;
  if cent > 0 then
    t := t || case when t = '' then '' else ' e ' end || private.ate999(cent) || case when cent = 1 then ' centavo' else ' centavos' end;
  end if;
  return case when t = '' then 'zero reais' else t end;
end $f$;

-- todo valor em reais de um texto: onde começa, o tamanho (com o extenso, se já houver) e o valor
create or replace function private.dinheiros(p text) returns table (pos int, tam int, valor numeric)
language plpgsql immutable set search_path to '' as $f$
declare
  num text := '(\d{1,3}(?:\.\d{3})+|\d+)(?:,(\d{1,2}))?(?![.,]?\d)(\s+(?:mil|milh[ãa]o|milh[õo]es)\M)?';
  re text; m text[]; ini int := 1; i int; t text; n text;
begin
  if p is null then return; end if;
  re := '(?:R\$\s*' || num || '(?:\s+(?:de\s+)?rea(?:is|l)\M)?|(?<![\d.,$])' || num || '\s+(?:de\s+)?rea(?:is|l)\M)(?:\s*\([^()]*(?:reais|real|centavos?)\))?';
  loop
    i := regexp_instr(p, re, ini, 1, 0, 'i');
    exit when i = 0;
    t := regexp_substr(p, re, ini, 1, 'i');
    m := regexp_match(t, re, 'i');
    n := coalesce(m[1], m[4]);
    if m is not null and length(replace(n, '.', '')) <= 9 then
      pos := i; tam := length(t);
      valor := (replace(n, '.', '') || '.' || rpad(coalesce(m[2], m[5], '0'), 2, '0'))::numeric
        * case when lower(coalesce(m[3], m[6], '')) ~ 'milh' then 1000000 when lower(coalesce(m[3], m[6], '')) ~ 'mil' then 1000 else 1 end;
      -- "R$ 1,5 milhão": a vírgula é decimal do milhão
      return next;
    end if;
    ini := i + greatest(length(t), 1);
  end loop;
end $f$;

create or replace function private.dinheiro_extenso(p text) returns text
language plpgsql immutable set search_path to '' as $f$
declare d record; r text := ''; ini int := 1; e text;
begin
  for d in select * from private.dinheiros(p) order by pos loop
    e := private.extenso(d.valor);
    r := r || substr(p, ini, d.pos - ini) || case when e is null then substr(p, d.pos, d.tam) else private.moeda(d.valor) || ' (' || e || ')' end;
    ini := d.pos + d.tam;
  end loop;
  return r || substr(p, ini);
end $f$;

create or replace function private.lista_nomes(p text[]) returns text
language sql immutable set search_path to '' as $f$
  select case cardinality(p) when 0 then '' when 1 then p[1]
    else array_to_string(p[1:cardinality(p) - 1], ', ') || ' e ' || p[cardinality(p)] end
$f$;

-- ---------------------------------------------------------------- as partes e as frases de cada uma
create or replace function private.ata_lista_partes() returns table (parte text, ordem smallint, titulo text, padrao text)
language sql immutable set search_path to '' as $f$
  select * from (values
    ('abertura', 1::smallint, 'Abertura', '{data}, às {hora}, {local}, reuniu-se a {loja}, {oriente}, em {tipo}, no Grau de {grau}, com a presença de {presentes}, sob a direção do Venerável Mestre, irmão {veneravel}, {vigilantes}. {nomes_presentes} {justificados} {nomes_visitantes} {anotacao}'),
    ('ata_anterior', 2::smallint, 'Ata anterior', '{atas_lidas} {anotacao}'),
    ('expediente', 3::smallint, 'Expediente', 'No expediente, {pranchas} {anotacao}'),
    ('ordem_do_dia', 4::smallint, 'Ordem do dia', 'Na ordem do dia, {pauta} {anotacao}'),
    ('estudos', 5::smallint, 'Tempo de estudos', 'No tempo de estudos, {trabalhos} {anotacao}'),
    ('tronco', 6::smallint, 'Tronco de Beneficência', 'O Tronco de Beneficência recolheu {valor}. {anotacao}'),
    ('palavra', 7::smallint, 'Palavra a bem da Ordem', 'Na palavra a bem da Ordem, {anotacao}'),
    ('conclusoes', 8::smallint, 'Conclusões do Orador', 'O Orador, irmão {orador}, {anotacao}'),
    ('encerramento', 9::smallint, 'Encerramento', 'Nada mais havendo a tratar, o Venerável Mestre encerrou a sessão às {hora_fim}, e eu, {secretario}, Secretário, lavrei a presente ata, que, depois de lida e aprovada, será assinada.')
  ) v
$f$;

create or replace function private.ata_marcadores_lista() returns table (parte text, nome text, explicacao text)
language sql immutable set search_path to '' as $f$
  select * from (values
    ('*', 'data', 'A data da sessão por extenso: "Aos quinze dias do mês de dezembro…"'),
    ('*', 'dia', 'A data da sessão curta: "15 de dezembro de 2026"'),
    ('*', 'loja', 'O nome e o número da Loja'),
    ('*', 'grau', 'O grau da sessão'),
    ('*', 'tipo', 'O tipo da sessão: Sessão Ordinária, Sessão Magna…'),
    ('*', 'veneravel', 'Quem presidiu a sessão'),
    ('*', 'secretario', 'Quem secretariou a sessão'),
    ('*', 'orador', 'O Orador no dia da sessão'),
    ('*', 'numero_ata', 'O número da ata'),
    ('abertura', 'hora', 'A hora marcada, por extenso'),
    ('abertura', 'local', 'O local, já com "no", "na" ou "em"'),
    ('abertura', 'oriente', '"ao Oriente de" e a cidade da Loja'),
    ('abertura', 'presentes', 'Quantos irmãos do quadro e quantos visitantes'),
    ('abertura', 'vigilantes', '"com os Vigilantes" e os dois nomes'),
    ('abertura', 'nomes_presentes', 'Uma frase com o nome de quem esteve presente'),
    ('abertura', 'justificados', 'Uma frase com quem justificou a ausência'),
    ('abertura', 'nomes_visitantes', 'Uma frase com os visitantes, o grau e a Loja de cada um'),
    ('ata_anterior', 'atas_lidas', 'Uma frase com as atas aprovadas na sessão'),
    ('expediente', 'pranchas', 'Quantas pranchas foram lidas, de quem e o assunto'),
    ('ordem_do_dia', 'pauta', 'Os itens da pauta da sessão'),
    ('estudos', 'trabalhos', 'Quem apresentou trabalho e o título'),
    ('tronco', 'valor', 'O valor do Tronco, com o extenso'),
    ('encerramento', 'hora_fim', 'A hora em que a sessão acabou, por extenso')
  ) v
  union all
  select l.parte, 'anotacao', 'O que o Secretário anotou nesta parte' from private.ata_lista_partes() l where l.parte <> 'encerramento'
$f$;

-- ---------------------------------------------------------------- a montagem única (ata_rascunho e as partes usam esta)
create or replace function private.ata_montar(p_ata uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $function$
declare
  a public.atas;
  s public.sessoes;
  l public.lojas;
  v_meses text[] := array['janeiro','fevereiro','março','abril','maio','junho','julho','agosto','setembro','outubro','novembro','dezembro'];
  v_grau text;
  v_tipo text;
  v_cargo jsonb;
  v_pres text; v_npres int; v_just text; v_vis text; v_ant text; v_exp text; v_estudo text; v_tronco numeric;
  v_partes text[] := '{}'; v_quais text[] := '{}';
  f jsonb;
begin
  select * into a from public.atas where id = p_ata;
  select * into s from public.sessoes where id = a.sessao_id;
  select * into l from public.lojas where id = a.loja_id;
  if s.id is null then raise exception 'Ata sem sessão'; end if;

  v_grau := case s.grau when 1 then 'Aprendiz' when 2 then 'Companheiro' else 'Mestre' end;
  v_tipo := case s.tipo when 'ordinaria' then 'Sessão Ordinária' when 'magna' then 'Sessão Magna' || coalesce(' de ' || nullif(trim(s.finalidade), ''), '')
                        when 'estudos' then 'Sessão de Estudos' else 'Sessão' end;
  -- quem ocupava os cargos na data da sessão
  select jsonb_object_agg(c.codigo, i.nome) into v_cargo
  from public.mandatos m join public.loja_cargos c on c.id = m.cargo_id join public.irmaos i on i.id = m.irmao_id
  where m.loja_id = a.loja_id and s.data between m.inicio and m.fim
    and c.codigo in ('veneravel', 'primeiro_vigilante', 'segundo_vigilante', 'secretario', 'orador');

  select string_agg('Ir∴ ' || i.nome, ', ' order by i.nome), count(*) into v_pres, v_npres
  from public.presencas p join public.irmaos i on i.id = p.irmao_id where p.sessao_id = s.id and p.situacao = 'presente';
  select string_agg('Ir∴ ' || i.nome, ', ' order by i.nome) into v_just
  from public.presencas p join public.irmaos i on i.id = p.irmao_id where p.sessao_id = s.id and p.situacao = 'justificada';
  select string_agg('Ir∴ ' || v.nome
                    || coalesce(', ' || case v.grau when 1 then 'Aprendiz' when 2 then 'Companheiro' when 3 then 'Mestre' end, '')
                    || coalesce(', da ' || nullif(trim(v.loja_origem), '') || coalesce(' nº ' || nullif(trim(v.numero_loja), ''), ''), '')
                    || coalesce(', Oriente de ' || nullif(trim(v.oriente), ''), ''), '; ' order by v.nome) into v_vis
  from public.visitantes v where v.sessao_id = s.id;
  select string_agg(format('a ata nº %s, da sessão de %s', x.numero, to_char(coalesce(x.data_sessao, ss.data), 'DD/MM/YYYY')), '; ' order by ss.data) into v_ant
  from public.atas x left join public.sessoes ss on ss.id = x.sessao_id where x.aprovada_em_sessao_id = s.id;
  select string_agg(concat_ws(', ', nullif('nº ' || coalesce(nullif(trim(e.numero), ''), ''), 'nº '), nullif(trim(e.correspondente), ''), nullif(trim(e.assunto), '')), '; ' order by e.data) into v_exp
  from public.expediente e where e.lida_em_sessao_id = s.id;
  select string_agg(format('o Ir∴ %s apresentou o trabalho “%s”', i.nome, t.titulo), '; ') into v_estudo
  from public.trabalhos t join public.irmaos i on i.id = t.irmao_id where t.lido_em_sessao_id = s.id;
  select coalesce((select sum(c.valor) from public.tronco_contribuicoes c where c.tronco_sessao_id = ts.id and c.status = 'confirmada'), 0)
         + coalesce(ts.dinheiro, 0) into v_tronco
  from public.tronco_sessoes ts where ts.sessao_id = s.id;

  v_partes := v_partes || format('Aos %s dias do mês de %s de %s%s%s, reuniu-se a %s%s%s, em %s no Grau de %s, sob a presidência do Venerável Mestre %s%s.',
    extract(day from s.data)::int, v_meses[extract(month from s.data)::int], extract(year from s.data)::int,
    coalesce(', às ' || case when extract(minute from s.hora) = 0 then to_char(s.hora, 'FMHH24"h"') else to_char(s.hora, 'FMHH24"h"MI') end, ''),
    case when s.modalidade = 'online' then ', em reunião online' else coalesce(', em ' || nullif(trim(s.local), ''), '') end,
    trim(l.nome), coalesce(' nº ' || nullif(trim(l.numero::text), ''), ''), coalesce(', ao Oriente de ' || nullif(trim(l.cidade), ''), ''),
    v_tipo, v_grau,
    coalesce('Ir∴ ' || (v_cargo->>'veneravel'), '[nome]'),
    case when v_cargo ? 'primeiro_vigilante' or v_cargo ? 'segundo_vigilante'
         then format(', com os Vigilantes %s e %s', coalesce('Ir∴ ' || (v_cargo->>'primeiro_vigilante'), '[1º Vigilante]'),
                     coalesce('Ir∴ ' || (v_cargo->>'segundo_vigilante'), '[2º Vigilante]'))
         else '' end);
  v_partes := v_partes || case when v_npres > 0
    then format('Estiveram presentes %s obreiro%s do quadro: %s.', v_npres, case when v_npres = 1 then '' else 's' end, v_pres)
    else '[Presenças: a chamada desta sessão não foi registrada.]' end
    || coalesce(' Justificaram a ausência: ' || v_just || '.', '');
  if v_vis is not null then v_partes := v_partes || ('Visitantes: ' || v_vis || '.'); end if;
  v_quais := array_fill('abertura'::text, array[cardinality(v_partes)]);
  v_partes := v_partes || coalesce('Foi lida e aprovada ' || v_ant || '.', '[Leitura e aprovação da ata anterior.]');
  v_quais := v_quais || 'ata_anterior'::text;
  v_partes := v_partes || coalesce('Expediente lido: ' || v_exp || '.', '[Expediente: registre aqui o que foi lido.]');
  v_quais := v_quais || 'expediente'::text;
  if nullif(trim(s.pauta), '') is not null then v_partes := v_partes || ('Ordem do dia:' || E'\n' || trim(s.pauta)); v_quais := v_quais || 'ordem_do_dia'::text; end if;
  if v_estudo is not null then v_partes := v_partes || ('No tempo de estudos, ' || v_estudo || '.'); v_quais := v_quais || 'estudos'::text; end if;
  if coalesce(v_tronco, 0) > 0 then
    v_partes := v_partes || ('O Tronco de Beneficência rendeu ' || private.moeda(v_tronco) || '.');
  else
    v_partes := v_partes || '[Tronco de Beneficência: valor arrecadado.]'::text;
  end if;
  v_quais := v_quais || 'tronco'::text;
  v_partes := v_partes || '[Uso da palavra e deliberações: registre aqui.]'::text;
  v_quais := v_quais || 'palavra'::text;
  v_partes := v_partes || format('Nada mais havendo a tratar, o Venerável Mestre encerrou a sessão às [hora], e eu, %s, Secretário, lavrei a presente ata nº %s, que vai assinada por mim e pelo Venerável Mestre.',
    coalesce('Ir∴ ' || (v_cargo->>'secretario'), '[nome]'), a.numero);
  v_quais := v_quais || 'encerramento'::text;

  f := jsonb_build_object(
    'data', s.data, 'hora', s.hora, 'online', s.modalidade = 'online', 'local', nullif(trim(s.local), ''),
    'loja', trim(l.nome) || coalesce(' nº ' || nullif(trim(l.numero::text), ''), ''), 'cidade', nullif(trim(l.cidade), ''),
    'tipo', v_tipo, 'grau', v_grau, 'numero', a.numero, 'cargos', coalesce(v_cargo, '{}'), 'tronco', case when v_tronco > 0 then v_tronco end,
    'presentes', coalesce((select jsonb_agg(i.nome order by i.nome) from public.presencas p join public.irmaos i on i.id = p.irmao_id where p.sessao_id = s.id and p.situacao = 'presente'), '[]'),
    'justificados', coalesce((select jsonb_agg(i.nome order by i.nome) from public.presencas p join public.irmaos i on i.id = p.irmao_id where p.sessao_id = s.id and p.situacao = 'justificada'), '[]'),
    'visitantes', coalesce((select jsonb_agg(v.nome
        || coalesce(', ' || case v.grau when 1 then 'Aprendiz' when 2 then 'Companheiro' when 3 then 'Mestre' end, '')
        || coalesce(', da ' || nullif(trim(v.loja_origem), '') || coalesce(' nº ' || nullif(trim(v.numero_loja), ''), ''), '')
        || coalesce(', Oriente de ' || nullif(trim(v.oriente), ''), '') order by v.nome) from public.visitantes v where v.sessao_id = s.id), '[]'),
    'atas', coalesce((select jsonb_agg(format('nº %s, da sessão de %s', x.numero, to_char(coalesce(x.data_sessao, ss.data), 'DD/MM/YYYY')) order by x.numero)
        from public.atas x left join public.sessoes ss on ss.id = x.sessao_id where x.aprovada_em_sessao_id = s.id), '[]'),
    'pranchas', coalesce((select jsonb_agg(jsonb_build_object('numero', nullif(trim(e.numero), ''), 'sentido', e.sentido, 'de', nullif(trim(e.correspondente), ''), 'assunto', nullif(trim(e.assunto), '')) order by e.data, e.criado_em)
        from public.expediente e where e.lida_em_sessao_id = s.id), '[]'),
    'trabalhos', coalesce((select jsonb_agg(jsonb_build_object('irmao', i.nome, 'titulo', t.titulo) order by i.nome) from public.trabalhos t join public.irmaos i on i.id = t.irmao_id where t.lido_em_sessao_id = s.id), '[]'),
    'pauta', coalesce((select jsonb_agg(trim(x)) from regexp_split_to_table(coalesce(s.pauta, ''), '[\r\n]+') x where trim(x) <> ''), '[]'));

  return jsonb_build_object('fatos', f, 'blocos',
    (select jsonb_agg(jsonb_build_object('parte', v_quais[n], 'texto', v_partes[n]) order by n) from generate_subscripts(v_partes, 1) n));
end $function$;

create or replace function public.ata_rascunho(p_ata uuid) returns text
language plpgsql stable security definer set search_path to '' as $function$
declare v_loja uuid;
begin
  select loja_id into v_loja from public.atas where id = p_ata;
  if v_loja is null or not (public.tem_permissao(v_loja, 'secretaria.editar') or public.tem_permissao(v_loja, 'loja.config')) then
    raise exception 'Sem permissão';
  end if;
  return (select string_agg(x.b->>'texto', E'\n\n' order by x.n) from jsonb_array_elements(private.ata_montar(p_ata)->'blocos') with ordinality x(b, n));
end $function$;

-- ---------------------------------------------------------------- as frases
create or replace function private.hora_extenso(p time) returns text
language sql immutable set search_path to '' as $f$
  select case when p is null then null else
    private.numero_extenso(extract(hour from p)::int, true) || case when extract(hour from p) in (0, 1) then ' hora' else ' horas' end
    || case when extract(minute from p) > 0 then ' e ' || private.numero_extenso(extract(minute from p)::int) || case when extract(minute from p) = 1 then ' minuto' else ' minutos' end else '' end end
$f$;

-- anotação que é só a hora ("encerrada às 22h15") vira a hora do encerramento
create or replace function private.hora_da_anotacao(p text) returns time
language plpgsql immutable set search_path to '' as $f$
declare m text[];
begin
  m := regexp_match(trim(coalesce(p, '')), '^(?:(?:a )?(?:sess[ãa]o )?(?:foi )?(?:encerr\w+|termin\w+|fim)?\s*(?:[àa]s)?\s*)(\d{1,2})\s*(?:h|:|horas?)\s*(?:e\s*)?(\d{2})?\s*(?:min\w*)?\.?$', 'i');
  if m is null or m[1]::int > 23 or coalesce(m[2], '0')::int > 59 then return null; end if;
  return make_time(m[1]::int, coalesce(m[2], '0')::int, 0);
end $f$;

-- anotação do Tronco que é só o valor ("rendeu R$ 321,00")
create or replace function private.valor_da_anotacao(p text) returns numeric
language plpgsql immutable set search_path to '' as $f$
declare v numeric; t text := trim(coalesce(p, '')); d record; r text;
begin
  if t ~ '^\d[\d.]*(,\d{1,2})?$' then t := 'R$ ' || t; end if;
  if (select count(*) from private.dinheiros(t)) <> 1 then return null; end if;
  select * into d from private.dinheiros(t);
  r := trim(substr(t, 1, d.pos - 1) || ' ' || substr(t, d.pos + d.tam), ' .;:');
  if r ~* '^(o )?(valor( de| do)? ?)?(tronco|saco)?( de benefic[êe]ncia)?( da (sess[ãa]o|noite))?\s*(rendeu|recolheu|arrecadou|deu|somou|foi( de)?|total( de)?|de)?$' then v := d.valor; end if;
  return v;
end $f$;

create or replace function private.ata_nomes_da_loja(p_ata uuid) returns table (id uuid, nome text, chave text)
language sql stable security definer set search_path to '' as $f$
  select i.id, i.nome, private.nome_chave(i.nome) from public.atas a join public.irmaos i on i.loja_id = a.loja_id where a.id = p_ata
  union all
  select v.id, v.nome, private.nome_chave(v.nome) from public.atas a join public.visitantes v on v.sessao_id = a.sessao_id where a.id = p_ata
$f$;

-- a anotação entra como foi escrita: maiúscula no começo e ponto no fim; depois de vírgula, minúscula
-- só quando a primeira palavra é comum (nome de pessoa ou de lugar fica como está)
create or replace function private.anotacao_em_frase(p_texto text, p_meio boolean, p_nomes text[]) returns text
language plpgsql immutable set search_path to '' as $f$
declare t text; w text; c text;
begin
  t := regexp_replace(coalesce(p_texto, ''), '(^|[\r\n])\s*[-•*]\s+', '\1', 'g');
  t := trim(regexp_replace(t, '\s+', ' ', 'g'));
  if t = '' then return ''; end if;
  if p_meio then
    w := substring(t from '^[[:alpha:]]+'); c := private.nome_chave(w);
    if w is not null and not (c = any (p_nomes)) and (length(w) = 1 or substr(w, 2) = lower(substr(w, 2))) and (
         c ~ '^(a|o|as|os|um|uma|e|em|no|na|nos|nas|ao|aos|de|do|da|dos|das|por|para|com|sem|foi|foram|houve|ha|nao|se|que|todos|irmao|irmaos|loja|compra|venda|proposta|leitura|convite|discussao|votacao|eleicao|visita|campanha|pedido|comunicado|aviso|agradecimento|doacao|pagamento|orcamento|reforma|leu|deu|agradeceu|pediu|ofereceu|propos|disse|fez|pos|lembrou|convidou)$'
         or c ~ '(ou|iu|aram|eram|iram)$'
         or c ~ '^(aprov|apresent|comunic|discut|inform|decid|vot|lid|adiad|autoriz|entreg|combin|eleit)[a-z]*(a|o|as|os)$') then
      t := lower(left(t, 1)) || substr(t, 2);
    end if;
  else
    t := upper(left(t, 1)) || substr(t, 2);
  end if;
  if t !~ '[.!?…]["”’)]?$' then t := t || '.'; end if;
  return t;
end $f$;

create or replace function private.ata_marcador_valores(f jsonb, p_parte text, p_ajustes jsonb, p_valor numeric) returns jsonb
language plpgsql stable set search_path to '' as $f$
declare
  m jsonb; d date := (f->>'data')::date; v_meses text[] := array['janeiro','fevereiro','março','abril','maio','junho','julho','agosto','setembro','outubro','novembro','dezembro'];
  ord text[] := array['a primeira','a segunda','a terceira','a quarta','a quinta','a sexta','a sétima','a oitava','a nona','a décima'];
  np int := jsonb_array_length(f->'presentes'); nv int := jsonb_array_length(f->'visitantes'); n int; t text; loc text := f->>'local';
begin
  m := jsonb_build_object(
    'data', case when extract(day from d) = 1 then 'Ao primeiro dia' else 'Aos ' || private.numero_extenso(extract(day from d)::int) || ' dias' end
      || ' do mês de ' || v_meses[extract(month from d)::int] || ' de ' || private.numero_extenso(extract(year from d)::int),
    'dia', case when extract(day from d) = 1 then '1º' else extract(day from d)::int::text end || ' de ' || v_meses[extract(month from d)::int] || ' de ' || extract(year from d)::int,
    'loja', f->>'loja', 'grau', f->>'grau', 'tipo', f->>'tipo', 'numero_ata', f->>'numero',
    'veneravel', coalesce(p_ajustes->>'veneravel', f->'cargos'->>'veneravel', '[nome do Venerável Mestre]'),
    'secretario', coalesce(p_ajustes->>'secretario', f->'cargos'->>'secretario', '[nome do Secretário]'),
    'orador', coalesce(f->'cargos'->>'orador', '[nome do Orador]'));
  if p_parte = 'abertura' then
    m := m || jsonb_build_object(
      'hora', coalesce(private.hora_extenso((f->>'hora')::time), '[hora]'),
      'local', case when (f->>'online')::boolean then 'em reunião online' when loc is null then 'em [local]'
        when loc ~* '^(no|na|em|nos|nas)\s' then lower(left(loc, 1)) || substr(loc, 2)
        when private.nome_chave(loc) ~ '^(templo|salao|edificio|predio|palacio|clube|centro|auditorio|oriente|espaco)\M' then 'no ' || loc
        when private.nome_chave(loc) ~ '^(loja|sede|rua|avenida|casa|sala|praca|chacara|potencia|fundacao)\M' then 'na ' || loc
        else 'em ' || loc end,
      'oriente', coalesce('ao Oriente de ' || (f->>'cidade'), ''),
      'presentes', case when np = 0 then '[número de presentes]' else private.numero_extenso(np) || case when np = 1 then ' irmão do quadro' else ' irmãos do quadro' end end
        || case when nv = 0 then '' else ' e ' || private.numero_extenso(nv) || case when nv = 1 then ' visitante' else ' visitantes' end end,
      'vigilantes', case when f->'cargos' ? 'primeiro_vigilante' or f->'cargos' ? 'segundo_vigilante'
        then 'com os Vigilantes, irmãos ' || coalesce(f->'cargos'->>'primeiro_vigilante', '[1º Vigilante]') || ' e ' || coalesce(f->'cargos'->>'segundo_vigilante', '[2º Vigilante]') else '' end,
      'nomes_presentes', case np when 0 then '' when 1 then 'Esteve presente o irmão ' || (f->'presentes'->>0) || '.'
        else 'Estiveram presentes os irmãos ' || private.lista_nomes(array(select jsonb_array_elements_text(f->'presentes'))) || '.' end,
      'justificados', case jsonb_array_length(f->'justificados') when 0 then '' when 1 then 'Justificou a ausência o irmão ' || (f->'justificados'->>0) || '.'
        else 'Justificaram a ausência os irmãos ' || private.lista_nomes(array(select jsonb_array_elements_text(f->'justificados'))) || '.' end,
      'nomes_visitantes', case nv when 0 then '' when 1 then 'Visitou a Loja o irmão ' || (f->'visitantes'->>0) || '.'
        else 'Visitaram a Loja os irmãos ' || (select string_agg(x.v, case when x.o = nv then '; e ' else '; ' end order by x.o) from jsonb_array_elements_text(f->'visitantes') with ordinality x(v, o)) || '.' end);
  elsif p_parte = 'ata_anterior' then
    n := jsonb_array_length(f->'atas');
    m := m || jsonb_build_object('atas_lidas', case n when 0 then '' when 1 then 'Lida a ata ' || (f->'atas'->>0) || ', foi aprovada.'
      else 'Lidas as atas ' || private.lista_nomes(array(select jsonb_array_elements_text(f->'atas'))) || ', foram aprovadas.' end);
  elsif p_parte = 'expediente' then
    n := jsonb_array_length(f->'pranchas');
    select string_agg(case when n = 1 then '' when x.o <= 10 and n <= 10 then ord[x.o] || ', ' else '' end
        || concat_ws(', ', 'nº ' || (x.p->>'numero'),
             case when private.nome_chave(x.p->>'de') ~ '^(loja|potencia|grande loja|secretaria|federacao|confederacao|assembleia|comissao|prefeitura|camara)\M' then case when x.p->>'sentido' = 'expedida' then 'para a ' else 'da ' end
                  when private.nome_chave(x.p->>'de') ~ '^(grande oriente|grao|gob|supremo|tribunal|conselho|irmao|delegado)\M' then case when x.p->>'sentido' = 'expedida' then 'para o ' else 'do ' end
                  when x.p->>'sentido' = 'expedida' then 'para ' else 'de ' end || (x.p->>'de'), 'com o assunto “' || (x.p->>'assunto') || '”'), '; ' order by x.o)
      into t from jsonb_array_elements(f->'pranchas') with ordinality x(p, o);
    m := m || jsonb_build_object('pranchas', case n when 0 then '' when 1 then 'foi lida uma prancha, ' || t || '.' else 'foram lidas ' || private.numero_extenso(n, true) || ' pranchas: ' || t || '.' end);
  elsif p_parte = 'ordem_do_dia' then
    n := jsonb_array_length(f->'pauta');
    m := m || jsonb_build_object('pauta', case n when 0 then '' else (case when n = 1 then 'constou da pauta: ' else 'constaram da pauta: ' end)
      || (select string_agg(regexp_replace(v, '[.;]+$', ''), '; ' order by o) from jsonb_array_elements_text(f->'pauta') with ordinality y(v, o)) || '.' end);
  elsif p_parte = 'estudos' then
    n := jsonb_array_length(f->'trabalhos');
    m := m || jsonb_build_object('trabalhos', case n when 0 then '' else
      (select string_agg(format('o irmão %s apresentou o trabalho “%s”', y.v->>'irmao', y.v->>'titulo'), case when y.o = n then ', e ' else ', ' end order by y.o) from jsonb_array_elements(f->'trabalhos') with ordinality y(v, o)) || '.' end);
  elsif p_parte = 'tronco' then
    m := m || jsonb_build_object('valor', coalesce(private.moeda(p_valor), '[valor arrecadado]'));
  elsif p_parte = 'encerramento' then
    m := m || jsonb_build_object('hora_fim', coalesce(private.hora_extenso((p_ajustes->>'hora_fim')::time), '[hora]'));
  end if;
  return m;
end $f$;

-- a frase de uma parte. p_com = false: só com os dados da sessão ("como estava").
create or replace function private.ata_frase(p_ata uuid, p_parte text, p_com boolean, f jsonb) returns text
language plpgsql stable security definer set search_path to '' as $f$
declare
  v_loja uuid; p public.ata_partes; mod text; m jsonb; k text; v text; anot text := ''; aj jsonb := '{}'; valor numeric := (f->>'tronco')::numeric;
  dado boolean; falta text; antes text; nomes text[]; h time; va numeric; esp text;
begin
  select loja_id into v_loja from public.atas where id = p_ata;
  select * into p from public.ata_partes where ata_id = p_ata and parte = p_parte;
  if p_com and coalesce(p.nao_houve, false) then return ''; end if;
  select coalesce((select x.texto from public.ata_modelos x where x.loja_id = v_loja and x.parte = p_parte), l.padrao) into mod from private.ata_lista_partes() l where l.parte = p_parte;
  if p_com then anot := trim(coalesce(p.anotacao, '')); aj := coalesce(p.ajustes, '{}'); end if;

  if p_parte = 'encerramento' and p_com then
    h := private.hora_da_anotacao(anot);
    if h is not null then anot := ''; if aj->>'hora_fim' is null then aj := aj || jsonb_build_object('hora_fim', h); end if; end if;
  elsif p_parte = 'tronco' and p_com then
    va := private.valor_da_anotacao(anot);
    if va is not null then anot := ''; valor := coalesce(valor, va); end if;
    valor := coalesce((p.decisoes->>'valor')::numeric, valor);
  end if;

  m := private.ata_marcador_valores(f, p_parte, aj, valor);
  select ml.nome into esp from private.ata_marcadores_lista() ml where ml.parte = p_parte and ml.nome in ('atas_lidas','pranchas','pauta','trabalhos');
  dado := esp is not null and coalesce(m->>esp, '') <> '';
  if anot = '' then
    falta := case p_parte
      when 'ata_anterior' then case when dado then '' else '[Leitura e aprovação da ata anterior.]' end
      when 'expediente' then case when dado then '' else '[registre aqui o que foi lido].' end
      when 'ordem_do_dia' then case when dado then '[Registre aqui o que foi decidido.]' else '[registre aqui o que foi tratado].' end
      when 'palavra' then '[registre aqui quem falou e o assunto].'
      when 'conclusoes' then '[registre aqui as conclusões].'
      else '' end;
    -- sem trabalho apresentado, a parte não entra no texto (como hoje)
    if p_parte = 'estudos' and not dado then return ''; end if;
  end if;

  for k, v in select key, value from jsonb_each_text(m) loop mod := replace(mod, '{' || k || '}', v); end loop;
  if p_parte = 'encerramento' then mod := '{anotacao} ' || replace(mod, '{anotacao}', '');
  elsif position('{anotacao}' in mod) = 0 then mod := mod || ' {anotacao}'; end if;
  mod := regexp_replace(mod, '\s+', ' ', 'g');
  antes := trim(split_part(mod, '{anotacao}', 1));
  if anot <> '' then
    select array_agg(distinct w) into nomes from private.ata_nomes_da_loja(p_ata) n, regexp_split_to_table(n.chave, ' ') w where length(w) > 2;
    anot := private.anotacao_em_frase(anot, antes ~ '[,:;]$', coalesce(nomes, '{}'));
  else anot := falta; end if;
  mod := replace(mod, '{anotacao}', coalesce(anot, ''));
  -- marcador vazio não pode deixar vírgula nem espaço sobrando
  mod := regexp_replace(mod, '\s+', ' ', 'g');
  mod := regexp_replace(mod, '(\s*,)+(\s*[,.;])', '\2', 'g');
  mod := regexp_replace(mod, '\s+([,.;:])', '\1', 'g');
  mod := trim(mod);
  return private.dinheiro_extenso(upper(left(mod, 1)) || substr(mod, 2));
end $f$;

-- ---------------------------------------------------------------- as conferências de uma parte
create or replace function private.ata_pontos(p_ata uuid, p_parte text, p_texto text, f jsonb) returns jsonb
language plpgsql stable security definer set search_path to '' as $f$
declare
  p public.ata_partes; r jsonb := '[]'; sess numeric := (f->>'tronco')::numeric; x record; m text[]; v_nome text; w text[]; c jsonb; n int; exato boolean; vistos text[] := '{}'; frase text;
begin
  select * into p from public.ata_partes where ata_id = p_ata and parte = p_parte;
  if coalesce(p.nao_houve, false) or coalesce(p_texto, '') = '' then return r; end if;

  -- valor diferente do Tronco da sessão
  if sess is not null and not coalesce(p.decisoes ? 'valor', false) then
    for frase in select t from regexp_split_to_table(coalesce(p.anotacao, ''), '(?<=[.!?])\s+|[\r\n]+') t loop
      if p_parte = 'tronco' and private.valor_da_anotacao(frase) is not null then
        if private.valor_da_anotacao(frase) <> sess then r := r || jsonb_build_object('tipo', 'valor', 'anotado', private.valor_da_anotacao(frase), 'sessao', sess); end if;
      elsif p_parte = 'tronco' or frase ~* '\mtronco\M' then
        for x in select distinct d.valor from private.dinheiros(frase) d where d.valor <> sess loop
          r := r || jsonb_build_object('tipo', 'valor', 'anotado', x.valor, 'sessao', sess);
        end loop;
      end if;
    end loop;
  end if;

  -- nome depois de "irmão", "Ir∴" ou "Ir." que não está no quadro nem entre os visitantes
  for m in select regexp_matches(p_texto, '(?:\m[Ii]rm[ãa]o|\mIRM[ÃA]O|\mI[Rr](?:∴|\.))\s*((?:[A-ZÀ-Ý][A-Za-zÀ-ÿ''’-]*)(?:\s+(?:(?:d[aeo]s?|D[AEO]S?)\s+)?[A-ZÀ-Ý][A-Za-zÀ-ÿ''’-]*)*)', 'g') loop
    v_nome := m[1];
    select array_agg(t order by o) into w from regexp_split_to_table(private.nome_chave(v_nome), ' ') with ordinality y(t, o)
      where t not in ('de','da','do','das','dos','orador','secretario','veneravel','mestre','vigilante','tesoureiro','hospitaleiro','chanceler','aprendiz','companheiro','primeiro','segundo','instalado','adjunto','arquiteto','cobridor','experto');
    continue when w is null or v_nome = any (vistos) or coalesce(p.decisoes->'nomes', '[]') ? v_nome;
    vistos := vistos || v_nome;
    select count(*), coalesce(bool_or(z.chave = array_to_string(w, ' ') or z.chave = private.nome_chave(v_nome)), false),
           jsonb_agg(jsonb_build_object('id', z.id, 'nome', z.nome) order by z.nome)
      into n, exato, c from private.ata_nomes_da_loja(p_ata) z where regexp_split_to_array(z.chave, ' ') @> w;
    if n = 0 then r := r || jsonb_build_object('tipo', 'nome', 'situacao', 'fora', 'nome', v_nome);
    elsif n > 1 and not exato then r := r || jsonb_build_object('tipo', 'nome', 'situacao', 'repetido', 'nome', v_nome, 'candidatos', c); end if;
  end loop;
  return r || coalesce(p.pontos, '[]');
end $f$;

-- ---------------------------------------------------------------- quem pode
create or replace function private.ata_para_escrever(p_ata uuid) returns public.atas
language plpgsql security definer set search_path to '' as $f$
declare a public.atas;
begin
  select * into a from public.atas where id = p_ata for update;
  if a.id is null or not coalesce(public.tem_permissao(a.loja_id, 'secretaria.editar'), false) then raise exception 'Sem permissão'; end if;
  if a.status <> 'rascunho' then raise exception 'Ata aprovada não pode ser alterada'; end if;
  if a.sessao_id is null then raise exception 'Ata sem sessão'; end if;
  return a;
end $f$;

create or replace function private.orador_de_hoje(p_loja uuid) returns table (irmao_id uuid, nome text, user_id uuid)
language sql stable security definer set search_path to '' as $f$
  select i.id, i.nome, i.user_id from public.mandatos m join public.loja_cargos c on c.id = m.cargo_id and c.codigo = 'orador'
  join public.irmaos i on i.id = m.irmao_id
  where m.loja_id = p_loja and private.hoje_br() between m.inicio and m.fim and i.situacao = 'ativo'
$f$;
create or replace function private.e_orador(p_loja uuid) returns boolean
language sql stable security definer set search_path to '' as $f$
  select coalesce(private.mfa_ok() and private.loja_liberada(p_loja)
    and exists (select 1 from private.orador_de_hoje(p_loja) o where o.user_id = auth.uid()), false)
$f$;

create or replace function private.ata_garantir_partes(p_ata uuid, p_loja uuid) returns void
language sql security definer set search_path to '' as $f$
  insert into public.ata_partes (ata_id, loja_id, parte, ordem) select p_ata, p_loja, l.parte, l.ordem from private.ata_lista_partes() l on conflict do nothing
$f$;

create or replace function private.ata_editada(p_ata uuid) returns boolean
language sql stable security definer set search_path to '' as $f$
  select trim(a.texto) <> ''
     and md5(a.texto) is distinct from (select g.marca from public.ata_montagens g where g.ata_id = a.id)
     and a.texto is distinct from (select string_agg(x.b->>'texto', E'\n\n' order by x.n) from jsonb_array_elements(private.ata_montar(a.id)->'blocos') with ordinality x(b, n))
  from public.atas a where a.id = p_ata
$f$;

-- ---------------------------------------------------------------- juntar
create or replace function private.ata_texto_junto(p_ata uuid) returns text
language plpgsql stable security definer set search_path to '' as $f$
declare v_loja uuid; f jsonb := private.ata_montar(p_ata)->'fatos'; sep text;
begin
  select loja_id into v_loja from public.atas where id = p_ata;
  sep := case when (select c.formato from public.ata_config c where c.loja_id = v_loja) = 'paragrafos' then E'\n' else ' ' end;
  return coalesce((select string_agg(t.texto, sep order by t.ordem) from (
    select l.ordem, private.dinheiro_extenso(trim(regexp_replace(coalesce(p.proposta, private.ata_frase(p_ata, l.parte, true, f)), '\s+', ' ', 'g'))) texto
    from private.ata_lista_partes() l left join public.ata_partes p on p.ata_id = p_ata and p.parte = l.parte
    where not coalesce(p.nao_houve, false)) t where t.texto <> ''), '');
end $f$;

create or replace function public.ata_juntar(p_ata uuid) returns text
language plpgsql stable security definer set search_path to '' as $f$
declare a public.atas;
begin
  select * into a from public.atas where id = p_ata;
  if a.id is null or not coalesce(public.tem_permissao(a.loja_id, 'secretaria.ler') and public.pode_ver_grau(a.loja_id, a.grau), false) then raise exception 'Sem permissão'; end if;
  return private.ata_texto_junto(p_ata);
end $f$;

-- ---------------------------------------------------------------- ler as partes
create or replace function public.ata_partes_da_ata(p_ata uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $f$
declare a public.atas; m jsonb; f jsonb; r jsonb; o record;
begin
  select * into a from public.atas where id = p_ata;
  if a.id is null or not coalesce(public.tem_permissao(a.loja_id, 'secretaria.ler') and public.pode_ver_grau(a.loja_id, a.grau), false) then raise exception 'Sem permissão'; end if;
  if a.sessao_id is null then raise exception 'Ata sem sessão'; end if;
  m := private.ata_montar(p_ata); f := m->'fatos';
  select * into o from private.orador_de_hoje(a.loja_id) limit 1;

  select jsonb_agg(to_jsonb(q) - 'ordem' order by q.ordem) into r from (
    select l.ordem, l.parte, l.titulo,
      (select string_agg(b->>'texto', E'\n\n') from jsonb_array_elements(m->'blocos') b where b->>'parte' = l.parte) as rascunho,
      d.dados, coalesce(jsonb_array_length(d.dados), 0) > 0 as tem_dados,
      b.base, b.base <> '' and b.base !~ '\[[^\]]+\]' as pronta,
      coalesce(p.anotacao, '') as anotacao, p.anotado_em, (select i.nome from public.irmaos i where i.loja_id = a.loja_id and i.user_id = p.anotado_por limit 1) as anotado_por,
      p.anotado_por is not distinct from auth.uid() as fui_eu,
      coalesce(p.nao_houve, false) as nao_houve, coalesce(p.ajustes, '{}') as ajustes,
      p.proposta, p.proposta_origem as origem, p.proposta_em,
      coalesce(p.anotado_em > p.proposta_em, false) as desatualizada,
      private.ata_pontos(p_ata, l.parte, p.proposta, f) as pontos,
      p.pedido_em, p.respondido_em
    from private.ata_lista_partes() l
    left join public.ata_partes p on p.ata_id = p_ata and p.parte = l.parte
    cross join lateral (select private.ata_frase(p_ata, l.parte, false, f) as base) b
    cross join lateral (select case l.parte
      when 'abertura' then jsonb_build_array(
          jsonb_build_array('Data', to_char((f->>'data')::date, 'DD/MM/YYYY')))
        || case when f->>'hora' is null then '[]' else jsonb_build_array(jsonb_build_array('Hora', regexp_replace(to_char((f->>'hora')::time, 'FMHH24"h"MI'), 'h00$', 'h'))) end
        || case when jsonb_array_length(f->'presentes') = 0 then '[]' else jsonb_build_array(jsonb_build_array('Presentes', jsonb_array_length(f->'presentes')::text || case when jsonb_array_length(f->'presentes') = 1 then ' irmão' else ' irmãos' end)) end
        || case when jsonb_array_length(f->'visitantes') = 0 then '[]' else jsonb_build_array(jsonb_build_array('Visitantes', jsonb_array_length(f->'visitantes')::text || case when jsonb_array_length(f->'visitantes') = 1 then ' visitante' else ' visitantes' end)) end
      when 'ata_anterior' then (select coalesce(jsonb_agg(jsonb_build_array('Ata aprovada', x)), '[]') from jsonb_array_elements_text(f->'atas') x)
      when 'expediente' then (select coalesce(jsonb_agg(jsonb_build_array('Prancha', concat_ws(', ', 'nº ' || (x->>'numero'), x->>'de', x->>'assunto'))), '[]') from jsonb_array_elements(f->'pranchas') x)
      when 'ordem_do_dia' then (select coalesce(jsonb_agg(jsonb_build_array('Pauta', x)), '[]') from jsonb_array_elements_text(f->'pauta') x)
      when 'estudos' then (select coalesce(jsonb_agg(jsonb_build_array('Trabalho', (x->>'titulo') || ', de ' || (x->>'irmao'))), '[]') from jsonb_array_elements(f->'trabalhos') x)
      when 'tronco' then case when f->>'tronco' is null then '[]' else jsonb_build_array(jsonb_build_array('Tronco', private.moeda((f->>'tronco')::numeric))) end
      when 'conclusoes' then case when f->'cargos'->>'orador' is null then '[]' else jsonb_build_array(jsonb_build_array('Orador', f->'cargos'->>'orador')) end
      when 'encerramento' then case when f->'cargos'->>'secretario' is null then '[]' else jsonb_build_array(jsonb_build_array('Secretário', f->'cargos'->>'secretario')) end
      else '[]' end as dados) d) q;

  return jsonb_build_object('partes', r,
    'editavel', a.status = 'rascunho' and coalesce(public.tem_permissao(a.loja_id, 'secretaria.editar'), false),
    'editada', private.ata_editada(p_ata),
    'escrita_em', (select max(proposta_em) from public.ata_partes where ata_id = p_ata),
    'salva_em', (select salvo_em from public.ata_montagens where ata_id = p_ata),
    'formato', coalesce((select c.formato from public.ata_config c where c.loja_id = a.loja_id), 'corrido'),
    'versoes', case when coalesce(public.tem_permissao(a.loja_id, 'secretaria.editar'), false) then coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'em', v.criado_em) order by v.criado_em desc) from public.ata_versoes v where v.ata_id = p_ata), '[]') else '[]' end,
    'nomes', case when coalesce(public.tem_permissao(a.loja_id, 'secretaria.editar'), false) then (select jsonb_agg(distinct n.nome order by n.nome) from private.ata_nomes_da_loja(p_ata) n) else '[]' end,
    'orador', o.nome,
    'cargos', f->'cargos',
    'sessao', jsonb_build_object('presentes', jsonb_array_length(f->'presentes'), 'justificados', jsonb_array_length(f->'justificados'), 'visitantes', jsonb_array_length(f->'visitantes'),
      'pranchas', jsonb_array_length(f->'pranchas'), 'trabalhos', jsonb_array_length(f->'trabalhos'), 'tronco', f->'tronco', 'nomes', f->'presentes'));
end $f$;

-- ---------------------------------------------------------------- anotar (p_visto = a hora da versão que a pessoa tinha na tela)
create or replace function private.ata_gravar_anotacao(p_ata uuid, p_parte text, p_texto text, p_nao_houve boolean, p_ajustes jsonb, p_visto timestamptz) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare p public.ata_partes; v_texto text; v_aj jsonb;
begin
  select * into p from public.ata_partes where ata_id = p_ata and parte = p_parte for update;
  if p.ata_id is null then raise exception 'Parte desconhecida'; end if;
  if length(coalesce(p_texto, '')) > 4000 then raise exception 'A anotação passa de 4.000 letras. Encurte o texto desta parte.'; end if;
  if coalesce(p_nao_houve, false) and p_parte in ('abertura', 'encerramento') then raise exception 'Esta parte sempre entra na ata'; end if;
  v_texto := coalesce(p_texto, p.anotacao);
  v_aj := jsonb_strip_nulls(coalesce(p_ajustes, p.ajustes));
  if exists (select 1 from jsonb_object_keys(v_aj) k where k not in ('hora_fim', 'veneravel', 'secretario')) then raise exception 'Ajuste desconhecido'; end if;
  if v_aj ? 'hora_fim' then perform (v_aj->>'hora_fim')::time; end if;
  if length(coalesce(v_aj->>'veneravel', '')) > 120 or length(coalesce(v_aj->>'secretario', '')) > 120 then raise exception 'Nome muito longo'; end if;
  if v_texto = p.anotacao and coalesce(p_nao_houve, p.nao_houve) = p.nao_houve and v_aj = p.ajustes then
    return jsonb_build_object('salvo', true, 'anotado_em', p.anotado_em);
  end if;
  if p.anotado_em is distinct from p_visto then
    return jsonb_build_object('salvo', false, 'conflito', true, 'anotacao', p.anotacao, 'nao_houve', p.nao_houve, 'ajustes', p.ajustes, 'anotado_em', p.anotado_em,
      'por', (select i.nome from public.irmaos i where i.loja_id = p.loja_id and i.user_id = p.anotado_por limit 1));
  end if;
  update public.ata_partes set anotacao = v_texto, nao_houve = coalesce(p_nao_houve, nao_houve), ajustes = v_aj, anotado_por = auth.uid(), anotado_em = clock_timestamp(),
    decisoes = case when v_texto = anotacao then decisoes else '{}' end
  where ata_id = p_ata and parte = p_parte returning * into p;
  return jsonb_build_object('salvo', true, 'anotado_em', p.anotado_em);
end $f$;

create or replace function public.ata_anotar(p_ata uuid, p_parte text, p_texto text, p_nao_houve boolean default null, p_ajustes jsonb default null, p_visto timestamptz default null) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare a public.atas := private.ata_para_escrever(p_ata);
begin
  perform private.ata_garantir_partes(p_ata, a.loja_id);
  return private.ata_gravar_anotacao(p_ata, p_parte, p_texto, p_nao_houve, p_ajustes, p_visto);
end $f$;

-- ---------------------------------------------------------------- escrever com as frases da Loja
create or replace function public.ata_escrever_com_frases(p_ata uuid) returns void
language plpgsql security definer set search_path to '' as $f$
declare a public.atas := private.ata_para_escrever(p_ata); f jsonb;
begin
  perform private.ata_garantir_partes(p_ata, a.loja_id);
  f := private.ata_montar(p_ata)->'fatos';
  update public.ata_partes p set proposta = private.ata_frase(p_ata, p.parte, true, f), proposta_origem = 'frases', proposta_em = clock_timestamp(), pontos = '[]',
    decisoes = '{}'  -- o texto volta a ser o da anotação, então as conferências são feitas de novo
    where p.ata_id = p_ata;
end $f$;

-- "Editar" (p_texto) e "Voltar ao que estava" (p_texto nulo), só naquela parte
create or replace function public.ata_proposta(p_ata uuid, p_parte text, p_texto text default null) returns void
language plpgsql security definer set search_path to '' as $f$
declare a public.atas := private.ata_para_escrever(p_ata); f jsonb;
begin
  if length(coalesce(p_texto, '')) > 20000 then raise exception 'Texto muito longo'; end if;
  perform private.ata_garantir_partes(p_ata, a.loja_id);
  f := private.ata_montar(p_ata)->'fatos';
  update public.ata_partes set
    proposta = case when p_texto is null then private.ata_frase(p_ata, p_parte, false, f) else private.dinheiro_extenso(trim(regexp_replace(p_texto, '\s+', ' ', 'g'))) end,
    pontos = '[]', proposta_origem = coalesce(proposta_origem, 'frases'), proposta_em = clock_timestamp(),
    decisoes = case when p_texto is null then '{}' else decisoes end
  where ata_id = p_ata and parte = p_parte;
  if not found then raise exception 'Parte desconhecida'; end if;
end $f$;

-- resposta a uma conferência: valor (p_para = o valor que fica), nome (p_para = nome certo, ou nulo para deixar assim), ia (tira o aviso p_de)
create or replace function public.ata_resolver(p_ata uuid, p_parte text, p_tipo text, p_de text, p_para text default null) returns void
language plpgsql security definer set search_path to '' as $f$
declare a public.atas := private.ata_para_escrever(p_ata); p public.ata_partes; d record; v numeric; r text := ''; ini int := 1; t text;
begin
  select * into p from public.ata_partes where ata_id = p_ata and parte = p_parte for update;
  if p.proposta is null then raise exception 'Escreva a ata antes de conferir'; end if;
  t := p.proposta;
  if p_tipo = 'valor' then
    v := p_para::numeric;
    if v is null or v <= 0 then raise exception 'Valor inválido'; end if;
    -- troca o outro valor onde ele aparece nesta parte
    for d in select * from private.dinheiros(t) order by pos loop
      if d.valor in (p_de::numeric, (private.ata_montar(p_ata)->'fatos'->>'tronco')::numeric) then
        r := r || substr(t, ini, d.pos - ini) || private.moeda(v); ini := d.pos + d.tam;
      end if;
    end loop;
    t := private.dinheiro_extenso(r || substr(t, ini));
    update public.ata_partes set proposta = t, decisoes = decisoes || jsonb_build_object('valor', v) where ata_id = p_ata and parte = p_parte;
  elsif p_tipo = 'nome' then
    if p_para is null then
      update public.ata_partes set decisoes = jsonb_set(decisoes, '{nomes}', coalesce(decisoes->'nomes', '[]') || to_jsonb(p_de)) where ata_id = p_ata and parte = p_parte;
    else
      if not exists (select 1 from private.ata_nomes_da_loja(p_ata) n where n.nome = p_para) then raise exception 'Escolha um irmão do quadro ou um visitante da sessão'; end if;
      update public.ata_partes set proposta = replace(t, p_de, p_para) where ata_id = p_ata and parte = p_parte;
    end if;
  elsif p_tipo = 'ia' then
    update public.ata_partes set pontos = coalesce((select jsonb_agg(x) from jsonb_array_elements(pontos) x where x->>'texto' is distinct from p_de), '[]') where ata_id = p_ata and parte = p_parte;
  else raise exception 'Conferência desconhecida'; end if;
end $f$;

-- ---------------------------------------------------------------- salvar o texto junto
create or replace function public.ata_salvar(p_ata uuid, p_trocar boolean default false) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare a public.atas := private.ata_para_escrever(p_ata); t text; mexida boolean;
begin
  if not exists (select 1 from public.ata_partes where ata_id = p_ata and proposta is not null) then raise exception 'Escreva a ata antes de salvar'; end if;
  t := private.ata_texto_junto(p_ata);
  mexida := private.ata_editada(p_ata) and t <> a.texto;
  if mexida and not coalesce(p_trocar, false) then return jsonb_build_object('salvo', false, 'editada', true); end if;
  if trim(a.texto) <> '' and a.texto <> t then
    insert into public.ata_versoes (ata_id, loja_id, texto, criado_por) values (p_ata, a.loja_id, a.texto, auth.uid());
    delete from public.ata_versoes where ata_id = p_ata and id not in (select id from public.ata_versoes where ata_id = p_ata order by criado_em desc limit 10);
  end if;
  update public.atas set texto = t where id = p_ata;
  insert into public.ata_montagens (ata_id, loja_id, marca) values (p_ata, a.loja_id, md5(t)) on conflict (ata_id) do update set marca = excluded.marca, salvo_em = now();
  return jsonb_build_object('salvo', true);
end $f$;

create or replace function public.ata_voltar_versao(p_ata uuid, p_versao uuid) returns void
language plpgsql security definer set search_path to '' as $f$
declare a public.atas := private.ata_para_escrever(p_ata); t text;
begin
  select texto into t from public.ata_versoes where id = p_versao and ata_id = p_ata;
  if t is null then raise exception 'Versão não encontrada'; end if;
  if trim(a.texto) <> '' and a.texto <> t then insert into public.ata_versoes (ata_id, loja_id, texto, criado_por) values (p_ata, a.loja_id, a.texto, auth.uid()); end if;
  delete from public.ata_versoes where id = p_versao;
  update public.atas set texto = t where id = p_ata;
end $f$;

-- ---------------------------------------------------------------- o Orador escreve só a parte dele
create or replace function public.ata_pedir_orador(p_ata uuid) returns text
language plpgsql security definer set search_path to '' as $f$
declare a public.atas := private.ata_para_escrever(p_ata); o record;
begin
  select * into o from private.orador_de_hoje(a.loja_id) limit 1;
  if o.irmao_id is null then raise exception 'Nenhum irmão ocupa o cargo de Orador hoje'; end if;
  if o.user_id is null then raise exception 'O Orador ainda não tem acesso ao sistema'; end if;
  perform private.ata_garantir_partes(p_ata, a.loja_id);
  update public.ata_partes set pedido_em = now(), pedido_por = auth.uid(), respondido_em = null where ata_id = p_ata and parte = 'conclusoes';
  return o.nome;
end $f$;

-- pedidos abertos para quem é o Orador hoje (uma ata, ou todas). Só a data da sessão e a parte dele.
create or replace function public.ata_orador(p_loja uuid, p_ata uuid default null) returns table (ata_id uuid, data date, tipo text, finalidade text, grau smallint, modalidade text, pedido_em timestamptz, anotacao text, anotado_em timestamptz)
language sql stable security definer set search_path to '' as $f$
  select a.id, s.data, s.tipo::text, s.finalidade, s.grau, s.modalidade::text, p.pedido_em, p.anotacao, p.anotado_em
  from public.ata_partes p join public.atas a on a.id = p.ata_id join public.sessoes s on s.id = a.sessao_id
  where private.e_orador(p_loja) and p.loja_id = p_loja and p.parte = 'conclusoes' and a.status = 'rascunho'
    and p.pedido_em is not null and p.respondido_em is null and (p_ata is null or a.id = p_ata)
  order by s.data
$f$;

create or replace function public.ata_orador_enviar(p_ata uuid, p_texto text, p_visto timestamptz default null) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare a public.atas; r jsonb;
begin
  select * into a from public.atas where id = p_ata for update;
  if a.id is null or not private.e_orador(a.loja_id)
     or not exists (select 1 from public.ata_partes where ata_id = p_ata and parte = 'conclusoes' and pedido_em is not null and respondido_em is null) then raise exception 'Sem permissão'; end if;
  if a.status <> 'rascunho' then raise exception 'Ata aprovada não pode ser alterada'; end if;
  if trim(coalesce(p_texto, '')) = '' then raise exception 'Escreva as suas conclusões antes de enviar'; end if;
  r := private.ata_gravar_anotacao(p_ata, 'conclusoes', p_texto, false, null, p_visto);
  if (r->>'salvo')::boolean then update public.ata_partes set respondido_em = now() where ata_id = p_ata and parte = 'conclusoes'; end if;
  return r;
end $f$;

-- ---------------------------------------------------------------- Frases da Loja e formato
create or replace function public.ata_modelos_listar(p_loja uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $f$
begin
  if not coalesce(public.tem_permissao(p_loja, 'secretaria.ler'), false) then raise exception 'Sem permissão'; end if;
  return jsonb_build_object(
    'formato', coalesce((select c.formato from public.ata_config c where c.loja_id = p_loja), 'corrido'),
    'partes', (select jsonb_agg(jsonb_build_object('parte', l.parte, 'titulo', l.titulo, 'padrao', l.padrao, 'texto', coalesce(m.texto, l.padrao), 'da_loja', m.texto is not null,
      'marcadores', (select jsonb_agg(jsonb_build_object('nome', x.nome, 'explicacao', x.explicacao) order by x.parte = '*', x.nome) from private.ata_marcadores_lista() x where x.parte in (l.parte, '*'))) order by l.ordem)
      from private.ata_lista_partes() l left join public.ata_modelos m on m.loja_id = p_loja and m.parte = l.parte));
end $f$;

create or replace function public.ata_modelo_salvar(p_loja uuid, p_parte text, p_texto text default null) returns void
language plpgsql security definer set search_path to '' as $f$
declare t text := trim(regexp_replace(coalesce(p_texto, ''), '\s+', ' ', 'g')); x text; v_padrao text;
begin
  if not coalesce(public.tem_permissao(p_loja, 'secretaria.editar'), false) then raise exception 'Sem permissão'; end if;
  select padrao into v_padrao from private.ata_lista_partes() where parte = p_parte;
  if v_padrao is null then raise exception 'Parte desconhecida'; end if;
  if t = '' or t = v_padrao then delete from public.ata_modelos where loja_id = p_loja and parte = p_parte; return; end if;
  if length(t) > 2000 then raise exception 'A frase passa de 2.000 letras'; end if;
  for x in select (regexp_matches(t, '\{([^{}]*)\}', 'g'))[1] loop
    if not exists (select 1 from private.ata_marcadores_lista() m where m.parte in (p_parte, '*') and m.nome = x) then
      raise exception 'O marcador {%} não vale nesta parte. Use um dos que estão na lista.', x;
    end if;
  end loop;
  if regexp_replace(t, '\{[^{}]*\}', '', 'g') ~ '[{}]' then raise exception 'Há uma chave aberta ou fechada sem o par'; end if;
  if p_parte = 'encerramento' and position('{secretario}' in t) = 0 then raise exception 'O encerramento precisa do marcador {secretario}: a última frase é a do Secretário'; end if;
  insert into public.ata_modelos (loja_id, parte, texto, atualizado_por) values (p_loja, p_parte, t, auth.uid())
    on conflict (loja_id, parte) do update set texto = excluded.texto, atualizado_por = excluded.atualizado_por, atualizado_em = now();
end $f$;

create or replace function public.ata_formato_salvar(p_loja uuid, p_formato text) returns void
language plpgsql security definer set search_path to '' as $f$
begin
  if not coalesce(public.tem_permissao(p_loja, 'secretaria.editar'), false) then raise exception 'Sem permissão'; end if;
  if p_formato is null or p_formato not in ('corrido', 'paragrafos') then raise exception 'Formato desconhecido'; end if;
  insert into public.ata_config (loja_id, formato) values (p_loja, p_formato) on conflict (loja_id) do update set formato = excluded.formato;
end $f$;

-- ---------------------------------------------------------------- quem chama
do $$ declare r record; begin
  for r in select p.oid::regprocedure f, n.nspname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'private' and p.proname in ('ate999','numero_extenso','extenso','dinheiros','dinheiro_extenso','lista_nomes','ata_lista_partes','ata_marcadores_lista','ata_montar','hora_extenso','hora_da_anotacao','valor_da_anotacao','ata_nomes_da_loja','anotacao_em_frase','ata_marcador_valores','ata_frase','ata_pontos','ata_para_escrever','orador_de_hoje','e_orador','ata_garantir_partes','ata_editada','ata_texto_junto','ata_gravar_anotacao'))
       or (n.nspname = 'public' and p.proname in ('ata_rascunho','ata_juntar','ata_partes_da_ata','ata_anotar','ata_escrever_com_frases','ata_proposta','ata_resolver','ata_salvar','ata_voltar_versao','ata_pedir_orador','ata_orador','ata_orador_enviar','ata_modelos_listar','ata_modelo_salvar','ata_formato_salvar'))
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.f);
    if r.nspname = 'public' then execute format('grant execute on function %s to authenticated', r.f); end if;
  end loop;
end $$;
