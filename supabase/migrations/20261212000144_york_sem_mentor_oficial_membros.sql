-- York (12/12, decisão do Lucas: "pode tirar os dois"): Oficial de Membros e Mentor vieram da Regra 104 da
-- Grande Loja Unida da Inglaterra e não estão no ritual do GOB. Saem do modelo do rito.
-- Loja no York com um desses cargos: sem mandato, o cargo é apagado; com mandato, vira cargo extra da Loja
-- (o histórico fica, como na troca de rito). A ordem dos demais sobe duas posições.

do $$
declare
  v_rito uuid;
begin
  select id into v_rito from public.ritos where sigla = 'YORK';
  if v_rito is null then return; end if;
  perform set_config('malhete.sistema', 'on', true);

  delete from public.loja_cargos c
   using public.rito_cargos r
   where r.rito_id = v_rito and r.codigo in ('oficial_membros', 'mentor') and c.rito_cargo_id = r.id
     and not exists (select 1 from public.mandatos m where m.cargo_id = c.id);

  update public.loja_cargos c set rito_cargo_id = null
    from public.rito_cargos r
   where r.rito_id = v_rito and r.codigo in ('oficial_membros', 'mentor') and c.rito_cargo_id = r.id;

  delete from public.rito_cargos where rito_id = v_rito and codigo in ('oficial_membros', 'mentor');

  update public.rito_cargos set ordem = ordem - 2 where rito_id = v_rito and ordem between 13 and 22;
  update public.loja_cargos c set ordem = r.ordem
    from public.rito_cargos r
   where r.rito_id = v_rito and c.rito_cargo_id = r.id and c.ordem <> r.ordem;

  perform set_config('malhete.sistema', 'off', true);
end $$;
