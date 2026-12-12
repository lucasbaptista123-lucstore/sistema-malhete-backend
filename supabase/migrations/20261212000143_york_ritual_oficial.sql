-- Rito de York conferido com o ritual oficial do Lucas (placa "Joias", 12/12). A lista vinha da Regra 104
-- da UGLE; o ritual brasileiro usa outros nomes:
--   Organista -> Mestre de Harmonia (código mestre_harmonia, o mesmo dos outros ritos)
--   Mordomo -> Mestre de Banquetes (mestre_banquetes)
--   Administrador de Caridade -> Mestre de Caridade (mesmo código)
--   Guarda Interno / Guarda Externo: nomes ficam, códigos passam aos dos cobridores (cobridor_interno /
--   cobridor_externo), para a troca de rito manter o irmão no cargo e as joias acharem o cargo.
-- Entra o Venerável Imediato (Past Master), que tem joia própria no ritual.
-- Oficial de Membros e Mentor não estão na placa: ficam até o Lucas confirmar com a lista de oficiais.
-- Ordem pela placa. Lojas já no York acompanham (mesmo id de cargo, mandatos ficam).

do $$
declare
  v_rito uuid;
begin
  select id into v_rito from public.ritos where sigla = 'YORK';
  if v_rito is null then return; end if;
  perform set_config('malhete.sistema', 'on', true);

  update public.rito_cargos r set codigo = n.novo, nome = n.nome
    from (values ('organista', 'mestre_harmonia', 'Mestre de Harmonia'),
                 ('mordomo', 'mestre_banquetes', 'Mestre de Banquetes'),
                 ('administrador_caridade', 'administrador_caridade', 'Mestre de Caridade'),
                 ('guarda_interno', 'cobridor_interno', 'Guarda Interno'),
                 ('guarda_externo', 'cobridor_externo', 'Guarda Externo')) n(antigo, novo, nome)
   where r.rito_id = v_rito and r.codigo = n.antigo
     and (n.antigo = n.novo or not exists (select 1 from public.rito_cargos x where x.rito_id = v_rito and x.codigo = n.novo));

  insert into public.rito_cargos (rito_id, codigo, nome, ordem, grau_acompanhado, permissoes)
  select v_rito, 'veneravel_imediato', 'Venerável Imediato', 2, null, '{}'
   where not exists (select 1 from public.rito_cargos x where x.rito_id = v_rito and x.codigo = 'veneravel_imediato');

  update public.rito_cargos r set ordem = o.ordem
    from (values ('veneravel', 1), ('veneravel_imediato', 2), ('primeiro_vigilante', 3), ('segundo_vigilante', 4),
                 ('capelao', 5), ('tesoureiro', 6), ('secretario', 7), ('mestre_cerimonias', 8), ('hospitaleiro', 9),
                 ('administrador_caridade', 10), ('oficial_membros', 11), ('mentor', 12), ('primeiro_diacono', 13),
                 ('segundo_diacono', 14), ('assistente_cerimonias', 15), ('mestre_harmonia', 16),
                 ('assistente_secretario', 17), ('cobridor_interno', 18), ('mestre_banquetes', 19),
                 ('cobridor_externo', 20), ('chanceler', 21), ('orador', 22)) o(codigo, ordem)
   where r.rito_id = v_rito and r.codigo = o.codigo;

  -- Lojas no York: o cargo segue o modelo pelo id (nome, código e ordem)
  update public.loja_cargos c set codigo = r.codigo, nome = r.nome, ordem = r.ordem
    from public.rito_cargos r
   where r.rito_id = v_rito and c.rito_cargo_id = r.id
     and (c.codigo, c.nome, c.ordem) is distinct from (r.codigo, r.nome, r.ordem)
     and not exists (select 1 from public.loja_cargos x where x.loja_id = c.loja_id and x.codigo = r.codigo and x.id <> c.id);

  insert into public.loja_cargos (loja_id, rito_cargo_id, codigo, nome, ordem, grau_acompanhado, permissoes)
  select l.id, r.id, r.codigo, r.nome, r.ordem, r.grau_acompanhado, r.permissoes
    from public.lojas l join public.rito_cargos r on r.rito_id = l.rito_id
   where l.rito_id = v_rito and r.codigo = 'veneravel_imediato'
     and not exists (select 1 from public.loja_cargos x where x.loja_id = l.id and x.codigo = r.codigo);

  perform set_config('malhete.sistema', 'off', true);
end $$;
