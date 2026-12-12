-- Rito Moderno conferido com o ritual oficial do Lucas (placa "Joias", 12/12). A lista era "A CONFIRMAR".
-- O ritual traz: Venerável, 1º e 2º Vigilantes, Orador, Secretário, Porta-Bandeira, Porta-Estandarte,
-- Chanceler, Tesoureiro, Mestre de Cerimônias, Hospitaleiro, Mestre de Banquetes, 1º, 2º e 3º Expertos,
-- Arquiteto, Mestre de Harmonia, Cobridor Interno, Cobridor Externo e Bibliotecário (sem Diáconos).
-- Mudanças: "Guarda do Templo" e "Guarda Externo" passam a Cobridor Interno e Cobridor Externo (com os
-- códigos dos cobridores, os mesmos dos outros ritos, para a troca de rito e as joias acharem o cargo) e
-- entra o 3º Experto. Lojas já no Moderno acompanham (mesmo id de cargo, mandatos ficam).

do $$
declare
  v_rito uuid;
begin
  select id into v_rito from public.ritos where sigla = 'MODERNO';
  if v_rito is null then return; end if;
  perform set_config('malhete.sistema', 'on', true);

  -- modelo do rito
  update public.rito_cargos set codigo = 'cobridor_interno', nome = 'Cobridor Interno'
   where rito_id = v_rito and codigo = 'guarda_templo'
     and not exists (select 1 from public.rito_cargos x where x.rito_id = v_rito and x.codigo = 'cobridor_interno');
  update public.rito_cargos set codigo = 'cobridor_externo', nome = 'Cobridor Externo'
   where rito_id = v_rito and codigo = 'guarda_externo'
     and not exists (select 1 from public.rito_cargos x where x.rito_id = v_rito and x.codigo = 'cobridor_externo');
  insert into public.rito_cargos (rito_id, codigo, nome, ordem, grau_acompanhado, permissoes)
  select v_rito, 'terceiro_experto', '3º Experto', 12, null, '{}'
   where not exists (select 1 from public.rito_cargos x where x.rito_id = v_rito and x.codigo = 'terceiro_experto');

  update public.rito_cargos r set ordem = o.ordem
    from (values ('terceiro_experto', 12), ('cobridor_interno', 13), ('cobridor_externo', 14), ('arquiteto', 15),
                 ('mestre_harmonia', 16), ('mestre_banquetes', 17), ('bibliotecario', 18),
                 ('porta_estandarte', 19), ('porta_bandeira', 20)) o(codigo, ordem)
   where r.rito_id = v_rito and r.codigo = o.codigo;

  -- Lojas no Moderno: o cargo segue o modelo pelo id (nome, código e ordem)
  update public.loja_cargos c set codigo = r.codigo, nome = r.nome, ordem = r.ordem
    from public.rito_cargos r
   where r.rito_id = v_rito and c.rito_cargo_id = r.id
     and (c.codigo, c.nome, c.ordem) is distinct from (r.codigo, r.nome, r.ordem)
     and not exists (select 1 from public.loja_cargos x where x.loja_id = c.loja_id and x.codigo = r.codigo and x.id <> c.id);

  insert into public.loja_cargos (loja_id, rito_cargo_id, codigo, nome, ordem, grau_acompanhado, permissoes)
  select l.id, r.id, r.codigo, r.nome, r.ordem, r.grau_acompanhado, r.permissoes
    from public.lojas l join public.rito_cargos r on r.rito_id = l.rito_id
   where l.rito_id = v_rito and r.codigo = 'terceiro_experto'
     and not exists (select 1 from public.loja_cargos x where x.loja_id = l.id and x.codigo = r.codigo);

  perform set_config('malhete.sistema', 'off', true);
end $$;
