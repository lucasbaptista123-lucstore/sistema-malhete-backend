-- LIXEIRA DE 30 DIAS (etapa 1, bloco 6). O que uma pessoa apaga pelo app (familiar, item da biblioteca, aviso, tema,
-- cargo extra e mandato) é copiado antes para `lixeira` e pode voltar com o mesmo id. A tabela original continua
-- perdendo a linha: nenhuma consulta do sistema muda e o arquivo da biblioteca deixa de abrir (biblioteca_le exige a linha).

create table public.lixeira (
  id uuid primary key default gen_random_uuid(),
  loja_id uuid not null references public.lojas(id) on delete cascade,
  tabela text not null check (tabela in ('familiares', 'biblioteca', 'mural', 'temas_trabalho', 'loja_cargos', 'mandatos')),
  registro_id uuid not null,
  titulo text not null,
  grau smallint,                       -- material, aviso e tema: ninguém abaixo do grau vê, nem aqui
  dados jsonb not null,                -- a linha como era
  junto jsonb,                         -- o que se soltou com ela (trabalhos ligados ao tema)
  autor_id uuid,                       -- aviso: usuário que escreveu
  apagado_por uuid,
  apagado_em timestamptz not null default now()
);
create index lixeira_loja_idx on public.lixeira (loja_id, apagado_em desc);
create index lixeira_apagado_em_idx on public.lixeira (apagado_em);
alter table public.lixeira enable row level security;
revoke all on public.lixeira from public, anon, authenticated;
comment on table public.lixeira is 'Sem política de propósito: o app só chega aqui pelas funções lixeira_*.';

-- arquivo de item que saiu de vez: a função `lixeira` (Edge) apaga do armazenamento e tira daqui
create table public.lixeira_arquivos (
  id uuid primary key default gen_random_uuid(),
  loja_id uuid,
  bucket text not null,
  caminho text not null,
  criado_em timestamptz not null default now()
);
alter table public.lixeira_arquivos enable row level security;
revoke all on public.lixeira_arquivos from public, anon, authenticated;

create or replace function private.guardar_na_lixeira() returns trigger
language plpgsql security definer set search_path to '' as $f$
declare
  v jsonb := to_jsonb(old);
  v_titulo text;
  v_grau smallint;
  v_junto jsonb;
  v_autor uuid;
begin
  if auth.uid() is null then return old; end if;
  case tg_table_name
    when 'familiares' then v_titulo := v->>'nome';
    when 'biblioteca' then v_titulo := v->>'titulo'; v_grau := (v->>'grau_minimo')::smallint;
    when 'mural' then
      v_titulo := v->>'titulo'; v_grau := (v->>'grau_minimo')::smallint; v_autor := (v->>'publicado_por')::uuid;
    when 'temas_trabalho' then
      v_titulo := v->>'titulo'; v_grau := (v->>'grau')::smallint;
      select jsonb_build_object('trabalhos', jsonb_agg(t.id)) into v_junto
      from public.trabalhos t where t.tema_id = (v->>'id')::uuid having count(*) > 0;
    when 'loja_cargos' then v_titulo := v->>'nome';
    when 'mandatos' then
      select concat_ws(', ', (select c.nome from public.loja_cargos c where c.id = (v->>'cargo_id')::uuid),
                             (select i.nome from public.irmaos i where i.id = (v->>'irmao_id')::uuid)) into v_titulo;
  end case;
  insert into public.lixeira (loja_id, tabela, registro_id, titulo, grau, dados, junto, autor_id, apagado_por)
  values ((v->>'loja_id')::uuid, tg_table_name, (v->>'id')::uuid, coalesce(nullif(trim(v_titulo), ''), 'Sem nome'),
          v_grau, v, v_junto, v_autor, auth.uid());
  return old;
end $f$;
revoke all on function private.guardar_na_lixeira() from public, anon, authenticated;

-- current_user = authenticated só quando a pessoa apaga pelo app. Cascata, limpeza da Loja e função do servidor
-- (troca de cargo, troca de rito) rodam como dono do banco e não enchem a Lixeira.
-- BEFORE porque a chave de trabalhos.tema_id solta os trabalhos antes de qualquer AFTER; zz_ para vir depois das travas.
do $d$ declare t text; begin
  foreach t in array array['familiares', 'biblioteca', 'mural', 'temas_trabalho', 'loja_cargos', 'mandatos'] loop
    execute format('create trigger zz_lixeira before delete on public.%I for each row when (current_user = ''authenticated'') execute function private.guardar_na_lixeira()', t);
  end loop;
end $d$;

-- quem pode apagar aquele registro hoje (as mesmas políticas de cada tabela). Cargo e mandato devolvem permissão:
-- só loja.config, mesmo que a Secretaria possa tirar o irmão do cargo.
create or replace function private.lixeira_pode_mexer(l public.lixeira) returns boolean
language sql stable security definer set search_path to '' as $f$
  -- coalesce: nulo (aviso sem autor, por exemplo) é não, nunca passa por "if not"
  select coalesce(l.loja_id in (select public.minhas_lojas())
    and (l.grau is null or public.pode_ver_grau(l.loja_id, l.grau))
    and case l.tabela
      when 'familiares' then public.tem_permissao(l.loja_id, 'cadastro.editar')
        or (l.dados->>'irmao_id')::uuid = public.meu_irmao_id(l.loja_id)
      when 'biblioteca' then public.tem_permissao(l.loja_id, 'biblioteca.editar')
      when 'mural' then public.tem_permissao(l.loja_id, 'mural.publicar') or public.tem_permissao(l.loja_id, 'secretaria.editar')
        or public.tem_permissao(l.loja_id, 'loja.config')
        -- quem escreveu desfaz o que ele mesmo apagou, não o que a Loja tirou do mural
        or (l.autor_id = auth.uid() and l.apagado_por = auth.uid())
      when 'temas_trabalho' then public.pode_avaliar(l.loja_id, l.grau)
      else public.tem_permissao(l.loja_id, 'loja.config')
    end, false)
$f$;
create or replace function private.lixeira_pode_ver(l public.lixeira) returns boolean
language sql stable security definer set search_path to '' as $f$
  select coalesce(l.loja_id in (select public.minhas_lojas())
    and (l.grau is null or public.pode_ver_grau(l.loja_id, l.grau))
    and (l.apagado_por = auth.uid() or l.autor_id = auth.uid() or private.lixeira_pode_mexer(l)), false)
$f$;
revoke all on function private.lixeira_pode_mexer(public.lixeira) from public, anon, authenticated;
revoke all on function private.lixeira_pode_ver(public.lixeira) from public, anon, authenticated;

create or replace function public.lixeira_listar(p_loja uuid)
returns table (id uuid, tabela text, registro_id uuid, titulo text, grau smallint, apagado_por text, fui_eu boolean, apagado_em timestamptz,
               dias int, pode_restaurar boolean)
language plpgsql stable security definer set search_path to '' as $f$
begin
  if auth.uid() is null or p_loja is null or p_loja not in (select public.minhas_lojas()) then
    raise exception 'Sem permissão';
  end if;
  return query
    select l.id, l.tabela, l.registro_id, l.titulo, l.grau,
           (select i.nome from public.irmaos i where i.loja_id = l.loja_id and i.user_id = l.apagado_por limit 1),
           l.apagado_por = auth.uid(), l.apagado_em,
           (l.apagado_em at time zone 'America/Sao_Paulo')::date + 30 - private.hoje_br(),
           private.lixeira_pode_mexer(l)
    from public.lixeira l
    where l.loja_id = p_loja
      and (l.apagado_em at time zone 'America/Sao_Paulo')::date + 30 >= private.hoje_br()
      and private.lixeira_pode_ver(l)
    order by l.apagado_em desc, l.id;
end $f$;

create or replace function public.lixeira_restaurar(p_id uuid) returns void
language plpgsql security definer set search_path to '' as $f$
declare
  l public.lixeira;
  d jsonb;
  c text;
  v_periodo daterange;
begin
  select * into l from public.lixeira where id = p_id for update;
  if auth.uid() is null or l.id is null or not private.lixeira_pode_ver(l) then
    raise exception 'Este item não está mais na Lixeira.';
  end if;
  if not private.lixeira_pode_mexer(l) then
    raise exception '%', case when l.tabela in ('loja_cargos', 'mandatos')
      then 'Só o Venerável Mestre devolve cargo.' else 'Você não pode restaurar este item.' end;
  end if;
  d := l.dados;
  -- conta de usuário que deixou de existir não impede a volta
  foreach c in array array['publicado_por', 'criado_por'] loop
    if d->>c is not null and not exists (select 1 from auth.users u where u.id = (d->>c)::uuid) then
      d := jsonb_set(d, array[c], 'null');
    end if;
  end loop;

  begin
    case l.tabela
      when 'familiares' then
        if not exists (select 1 from public.irmaos i where i.id = (d->>'irmao_id')::uuid and i.loja_id = l.loja_id) then
          raise exception 'O irmão não está mais no cadastro.';
        end if;
        insert into public.familiares select * from jsonb_populate_record(null::public.familiares, d);
      when 'biblioteca' then
        insert into public.biblioteca select * from jsonb_populate_record(null::public.biblioteca, d);
      when 'mural' then
        if d->>'autor_id' is not null and not exists (select 1 from public.irmaos i where i.id = (d->>'autor_id')::uuid) then
          d := jsonb_set(d, '{autor_id}', 'null');
        end if;
        insert into public.mural select * from jsonb_populate_record(null::public.mural, d);
        -- aviso antigo, sem autor, não pode voltar com o nome de quem restaurou
        if d->>'autor_id' is null then
          update public.mural set autor_id = null where id = l.registro_id and autor_id is not null;
        end if;
      when 'temas_trabalho' then
        insert into public.temas_trabalho select * from jsonb_populate_record(null::public.temas_trabalho, d);
        update public.trabalhos t set tema_id = l.registro_id
        where t.loja_id = l.loja_id and t.tema_id is null and t.grau = l.grau
          and t.id in (select x::uuid from jsonb_array_elements_text(coalesce(l.junto->'trabalhos', '[]')) x);
      when 'loja_cargos' then
        insert into public.loja_cargos select * from jsonb_populate_record(null::public.loja_cargos, d);
      when 'mandatos' then
        v_periodo := daterange((d->>'inicio')::date, (d->>'fim')::date, '[]');
        if not exists (select 1 from public.irmaos i where i.id = (d->>'irmao_id')::uuid and i.loja_id = l.loja_id
                         and i.situacao in ('ativo', 'licenciado')) then
          raise exception 'O irmão não está mais no cadastro.';
        end if;
        if not exists (select 1 from public.loja_cargos k where k.id = (d->>'cargo_id')::uuid) then
          raise exception 'O cargo não existe mais. Se ele estiver na Lixeira, restaure o cargo primeiro.';
        end if;
        if not exists (select 1 from public.gestoes g where g.id = (d->>'gestao_id')::uuid) then
          raise exception 'A gestão deste cargo não existe mais.';
        end if;
        if exists (select 1 from public.mandatos m where m.irmao_id = (d->>'irmao_id')::uuid
                     and daterange(m.inicio, m.fim, '[]') && v_periodo) then
          raise exception 'O irmão já ocupa outro cargo.';
        end if;
        if exists (select 1 from public.mandatos m where m.cargo_id = (d->>'cargo_id')::uuid
                     and daterange(m.inicio, m.fim, '[]') && v_periodo) then
          raise exception 'O cargo já tem outro irmão.';
        end if;
        insert into public.mandatos select * from jsonb_populate_record(null::public.mandatos, d);
    end case;
  exception when unique_violation then
    raise exception 'Já existe outro igual no lugar deste item.';
  end;
  delete from public.lixeira where id = l.id;
end $f$;

-- tira de vez: a linha some e o arquivo entra na fila de exclusão
create or replace function private.lixeira_descartar(l public.lixeira) returns void
language plpgsql security definer set search_path to '' as $f$
begin
  if l.tabela = 'biblioteca' and nullif(l.dados->>'arquivo_caminho', '') is not null then
    insert into public.lixeira_arquivos (loja_id, bucket, caminho) values (l.loja_id, 'biblioteca', l.dados->>'arquivo_caminho');
  end if;
  delete from public.lixeira where id = l.id;
end $f$;
revoke all on function private.lixeira_descartar(public.lixeira) from public, anon, authenticated;

create or replace function public.lixeira_apagar_de_vez(p_id uuid) returns void
language plpgsql security definer set search_path to '' as $f$
declare l public.lixeira;
begin
  select * into l from public.lixeira where id = p_id for update;
  if auth.uid() is null or l.id is null or not private.lixeira_pode_ver(l) then
    raise exception 'Este item não está mais na Lixeira.';
  end if;
  if not private.lixeira_pode_mexer(l) then raise exception 'Você não pode apagar este item de vez.'; end if;
  perform private.lixeira_descartar(l);
  insert into public.audit_log (loja_id, user_id, tabela, registro_id, acao)
  values (l.loja_id, auth.uid(), l.tabela, l.registro_id, 'apagado_de_vez');
end $f$;

-- fica 30 dias inteiros: sai na madrugada seguinte ao dia em que a tela disse "Some hoje"
create or replace function private.lixeira_limpar(p_hoje date default private.hoje_br(), p_loja uuid default null) returns int
language plpgsql security definer set search_path to '' as $f$
declare l public.lixeira; n int := 0;
begin
  for l in select * from public.lixeira x
           where (x.apagado_em at time zone 'America/Sao_Paulo')::date + 30 < p_hoje and (p_loja is null or x.loja_id = p_loja)
           for update skip locked loop
    perform private.lixeira_descartar(l);
    n := n + 1;
  end loop;
  return n;
end $f$;
revoke all on function private.lixeira_limpar(date, uuid) from public, anon, authenticated;

-- só a função `lixeira` (service_role): nunca devolve arquivo que ainda tenha dono
create or replace function public.lixeira_arquivos_pendentes() returns table (id uuid, bucket text, caminho text)
language sql stable security definer set search_path to '' as $f$
  select a.id, a.bucket, a.caminho from public.lixeira_arquivos a
  where not exists (select 1 from public.biblioteca b where b.arquivo_caminho = a.caminho)
    and not exists (select 1 from public.lixeira l where l.tabela = 'biblioteca' and l.dados->>'arquivo_caminho' = a.caminho)
  order by a.criado_em limit 100
$f$;
create or replace function public.lixeira_arquivos_apagados(p_ids uuid[]) returns void
language sql security definer set search_path to '' as $f$
  delete from public.lixeira_arquivos where id = any (p_ids)
$f$;

revoke all on function public.lixeira_listar(uuid), public.lixeira_restaurar(uuid), public.lixeira_apagar_de_vez(uuid),
  public.lixeira_arquivos_pendentes(), public.lixeira_arquivos_apagados(uuid[]) from public, anon, authenticated;
grant execute on function public.lixeira_listar(uuid), public.lixeira_restaurar(uuid), public.lixeira_apagar_de_vez(uuid) to authenticated;
grant execute on function public.lixeira_arquivos_pendentes(), public.lixeira_arquivos_apagados(uuid[]) to service_role;

-- 3h40 de Brasília. No OFICIAL, trocar o endereço e a chave publicável (como nas outras rotinas).
select cron.schedule('malhete-lixeira', '40 6 * * *', $c$
  select private.lixeira_limpar();
  select net.http_post(
    url := 'https://heblivnebprikxcjsuan.supabase.co/functions/v1/lixeira',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer sb_publishable_Ge7-D-NsdDZgZCHirtTpeA_lfAs0um8',
      'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'malhete_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000)
  where exists (select 1 from public.lixeira_arquivos)
$c$);
