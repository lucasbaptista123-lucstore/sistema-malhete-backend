-- Filtros salvos com nome (Painel da Tesouraria). Cada um vê e mexe só nos seus, na Loja em que salvou.
create table public.filtros_salvos (
  id uuid primary key default gen_random_uuid(),
  loja_id uuid not null references public.lojas(id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  tela text not null check (char_length(tela) between 1 and 40),
  nome text not null check (char_length(btrim(nome)) between 1 and 40),
  filtro jsonb not null check (jsonb_typeof(filtro) = 'object' and pg_column_size(filtro) < 2000),
  criado_em timestamptz not null default now(),
  unique (user_id, loja_id, tela, nome)
);
create index on public.filtros_salvos (loja_id);
alter table public.filtros_salvos enable row level security;
revoke all on public.filtros_salvos from anon, authenticated;
grant select, insert, delete on public.filtros_salvos to authenticated;
create policy proprio on public.filtros_salvos for all to authenticated
  using (user_id = (select auth.uid()) and (select public.tem_permissao(loja_id, 'tesouraria.ler')))
  with check (user_id = (select auth.uid()) and (select public.tem_permissao(loja_id, 'tesouraria.ler')));
