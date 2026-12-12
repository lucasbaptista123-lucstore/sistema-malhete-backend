# Recorte das joias dos ritos

Fotos das placas "Joias" dos rituais oficiais do GOB (mandadas pelo Lucas em 12/12/2026). As fotos NÃO entram no git:
a página ao lado mostra trechos do ritual. Peça de novo ao Lucas se precisar refazer.

Ambiente: `python3 -m venv img && img/bin/pip install opencv-python-headless numpy pillow`.

- Placas de quadros (Adonhiramita, Moderno, Schröder): `img/bin/python extrair2.py cfg_<rito>.json`.
  Endireita a grade pelos 4 cantos, separa os quadros pelas frestas claras, usa a borda de cada quadro como
  fundo, tira o nome escrito embaixo e o reflexo do fundo na borda, equilibra a cor pela fresta cinza.
  `cantos.py foto.jpg saida.png x,y ...` ajuda a achar os cantos.
- York (fundo lilás, sem quadros): `york_gc.py <pasta> assistente-secretario=12,24` (GrabCut por caixa marcada à mão
  sobre york_painel_full.png, gerado com os cantos [[262,961],[2280,1003],[2334,3708],[176,3830]] da foto).
- Conferência: `prancha.py <pasta> prancha.png` (cada joia sobre fundo claro e escuro).

Saída: 160 x 160 PNG transparente em app/public/joias/<rito>/. Mapa cargo -> arquivo em app/src/lib/joias.ts.
Regra do Lucas: cada rito com o desenho e a COR da própria placa; nunca usar joia de outro rito ou cargo.
