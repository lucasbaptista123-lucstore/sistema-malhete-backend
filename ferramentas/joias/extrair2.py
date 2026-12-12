import cv2, numpy as np, sys, json, os
cfg = json.loads(open(sys.argv[1]).read())
img = cv2.imread(cfg["src"])
tl, tr, br, bl = [np.float32(p) for p in cfg["cantos"]]
W = int((np.linalg.norm(tr - tl) + np.linalg.norm(br - bl)) / 2)
H = int((np.linalg.norm(bl - tl) + np.linalg.norm(br - tr)) / 2)
M = cv2.getPerspectiveTransform(np.float32([tl, tr, br, bl]), np.float32([[0, 0], [W, 0], [W, H], [0, H]]))
g = cv2.warpPerspective(img, M, (W, H), flags=cv2.INTER_CUBIC)
hsv = cv2.cvtColor(g, cv2.COLOR_BGR2HSV)
# "fresta": claro e pouco saturado (moldura cinza/branca entre os quadros)
fresta = ((hsv[..., 2] > cfg.get("v_fresta", 165)) & (hsv[..., 1] < cfg.get("s_fresta", 45))).astype(np.float32)
fresta = cv2.blur(fresta, (5, 5))

def corridas(perfil, lim, minimo):
    dentro = perfil < lim
    out, ini = [], None
    for i, v in enumerate(list(dentro) + [False]):
        if v and ini is None: ini = i
        if not v and ini is not None:
            if i - ini >= minimo: out.append((ini, i))
            ini = None
    return out

linhas = corridas(fresta.mean(1), cfg.get("lim_linha", 0.55), H * 0.08)
quadros = []
por_linha = []
for (y0, y1) in linhas:
    por_linha.append(corridas(fresta[y0:y1].mean(0), cfg.get("lim_col", 0.55), W * cfg.get("min_larg", 0.12)))
if cfg.get("colunas"):
    modelo = next(c for c in por_linha if len(c) == cfg["colunas"])
    for (y0, y1) in linhas:
        for (x0, x1) in modelo: quadros.append((y0, y1, x0, x1))
for (y0, y1) in ([] if cfg.get("colunas") else linhas):
    cols = corridas(fresta[y0:y1].mean(0), cfg.get("lim_col", 0.55), W * cfg.get("min_larg", 0.12))
    print("  linha", y0, y1, [(a, b - a) for a, b in cols])
    for (x0, x1) in cols: quadros.append((y0, y1, x0, x1))
print("linhas", len(linhas), "quadros", len(quadros), [ (b-a) for a,b in linhas])
# balanço de branco pela fresta
ref = g[fresta > 0.9].reshape(-1, 3).astype(np.float32).mean(0)
ganho = ref.mean() / ref
gb = np.clip(g.astype(np.float32) * ganho, 0, 255)
out = cfg["saida"]; os.makedirs(out, exist_ok=True)
nomes = cfg["nomes"]; tam = cfg.get("tam", 160)
dbg = []
for idx, (y0, y1, x0, x1) in enumerate(quadros):
    nome = nomes[idx] if idx < len(nomes) else f"extra{idx}"
    if not nome: continue
    m = cfg.get("margem", 10) + cfg.get("margem_extra", {}).get(nome, 0)
    t = gb[y0 + m:y1 - m, x0 + m:x1 - m]
    th, tw = t.shape[:2]
    anel = np.concatenate([t[:6].reshape(-1, 3), t[-6:].reshape(-1, 3), t[:, :6].reshape(-1, 3), t[:, -6:].reshape(-1, 3)])
    fundo = np.median(anel, axis=0)
    lab_t = cv2.cvtColor((t / 255).astype(np.float32), cv2.COLOR_BGR2LAB)
    lab_f = cv2.cvtColor((fundo.reshape(1, 1, 3) / 255).astype(np.float32), cv2.COLOR_BGR2LAB)[0, 0]
    d = np.linalg.norm(lab_t - lab_f, axis=2)
    d = cv2.GaussianBlur(d, (3, 3), 0)
    t0, t1 = cfg.get("limiar", [14, 32])
    alfa = np.clip((d - t0) / (t1 - t0), 0, 1)
    mask = (alfa > 0.5).astype(np.uint8)
    n, lab2, st2, _ = cv2.connectedComponentsWithStats(mask, connectivity=8)
    keep = np.zeros(n, bool)
    faixa = th * (1 - cfg.get("faixa_texto", 0.34))
    for i in range(1, n):
        x, y, w, h, ar = st2[i]
        if ar < cfg.get("min_area", 60): continue
        if y > faixa and h < th * 0.14: continue  # letras do nome
        borda = x <= 2 or y <= 2 or x + w >= tw - 2 or y + h >= th - 2
        if borda and (w < tw * 0.07 or h < th * 0.05): continue  # sobra da fresta
        keep[i] = True
    km = cv2.dilate(keep[lab2].astype(np.uint8), np.ones((5, 5), np.uint8)) > 0
    alfa = alfa * km
    ys, xs = np.where(alfa > 0.05)
    if len(xs) == 0: print("vazio", nome); continue
    X0, X1, Y0, Y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
    cor = t[Y0:Y1, X0:X1]; al = alfa[Y0:Y1, X0:X1]
    a3 = np.maximum(al, 1e-3)[..., None]
    limpo = np.clip((cor - (1 - a3) * fundo) / a3, 0, 255)
    limpo = np.where(al[..., None] > 0.02, limpo, 0)
    rgba = np.dstack([limpo, al * 255]).astype(np.uint8)
    h, w = rgba.shape[:2]
    esc = (tam - 6) / max(h, w)
    nw, nh = max(1, round(w * esc)), max(1, round(h * esc))
    peq = cv2.resize(rgba, (nw, nh), interpolation=cv2.INTER_AREA)
    tela = np.zeros((tam, tam, 4), np.uint8)
    tela[(tam - nh) // 2:(tam - nh) // 2 + nh, (tam - nw) // 2:(tam - nw) // 2 + nw] = peq
    cv2.imwrite(f"{out}/{nome}.png", tela)
    q = cv2.resize(t.astype(np.uint8), (120, int(120 * th / tw)))
    dbg.append((nome, q))
print("ok", out, len(quadros))
