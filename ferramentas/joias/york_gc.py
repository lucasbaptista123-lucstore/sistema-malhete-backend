import cv2, numpy as np, os, sys
g = cv2.imread("york_painel_full.png")
out = sys.argv[1] if len(sys.argv) > 1 else "york"
os.makedirs(out, exist_ok=True)
caixas = {
 "veneravel-imediato": (145, 8, 315, 132), "veneravel": (385, 22, 560, 122),
 "vigilante1": (55, 172, 180, 280), "vigilante2": (322, 172, 372, 280), "capelao": (538, 173, 637, 279),
 "secretario": (70, 312, 162, 422), "assistente-secretario": (303, 312, 392, 424), "cobridor-interno": (543, 316, 622, 424),
 "cobridor-externo": (100, 458, 152, 584), "tesoureiro": (333, 458, 387, 580), "mestre-cerimonias": (533, 452, 632, 578),
 "assistente-cerimonias": (73, 613, 162, 742), "hospitaleiro": (303, 620, 402, 737), "mestre-caridade": (548, 616, 622, 737),
 "diaconos": (58, 773, 182, 893), "mestre-harmonia": (308, 773, 397, 892), "mestre-banquetes": (538, 773, 637, 886),
}
hsv_all = cv2.cvtColor(g, cv2.COLOR_BGR2HSV)
navy_all = (hsv_all[..., 2] < 120) & (hsv_all[..., 0] > 105) & (hsv_all[..., 0] < 135) & (hsv_all[..., 1] > 70)
tam = 160
SENS = {k: tuple(map(float, v.split(","))) for k, v in (a.split("=") for a in sys.argv[2:])}
for nome, (a, b, c, d) in caixas.items():
    x0, y0, x1, y1 = a * 3, b * 3, c * 3, d * 3
    t = g[y0:y1, x0:x1].copy()
    th, tw = t.shape[:2]
    m = np.full((th, tw), cv2.GC_PR_BGD, np.uint8)
    # miolo provável de joia: diferença forte do fundo
    lt = cv2.cvtColor(t, cv2.COLOR_BGR2LAB).astype(np.float32)
    anel = np.concatenate([lt[:8].reshape(-1, 3), lt[-8:].reshape(-1, 3), lt[:, :8].reshape(-1, 3), lt[:, -8:].reshape(-1, 3)])
    lf = np.median(anel, axis=0)
    dist = np.linalg.norm(lt - lf, axis=2)
    pr, cf = SENS.get(nome, (22, 40))
    m[dist > pr] = cv2.GC_PR_FGD
    m[dist > cf] = cv2.GC_FGD
    m[navy_all[y0:y1, x0:x1]] = cv2.GC_BGD
    m[:6] = cv2.GC_BGD; m[-6:] = cv2.GC_BGD; m[:, :6] = cv2.GC_BGD; m[:, -6:] = cv2.GC_BGD
    bgd, fgd = np.zeros((1, 65)), np.zeros((1, 65))
    cv2.grabCut(t, m, None, bgd, fgd, 8, cv2.GC_INIT_WITH_MASK)
    fg = ((m == cv2.GC_FGD) | (m == cv2.GC_PR_FGD)).astype(np.uint8)
    fg = cv2.morphologyEx(fg, cv2.MORPH_OPEN, np.ones((3, 3), np.uint8))
    n, lab, st, _ = cv2.connectedComponentsWithStats(fg, connectivity=8)
    if n <= 1: print("vazio", nome); continue
    maior = st[1:, 4].max()
    keep = np.zeros(n, bool)
    for i in range(1, n):
        if st[i, 4] >= max(60, maior * 0.02): keep[i] = True
    fg = keep[lab].astype(np.uint8)
    al = cv2.GaussianBlur(fg.astype(np.float32), (0, 0), 0.9)
    al = np.clip(al * 1.15, 0, 1) * (cv2.dilate(fg, np.ones((3, 3), np.uint8)) > 0)
    ys, xs = np.where(al > 0.05)
    X0, X1, Y0, Y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
    rgba = np.dstack([t[Y0:Y1, X0:X1], (al[Y0:Y1, X0:X1] * 255).astype(np.uint8)])
    h, w = rgba.shape[:2]
    esc = (tam - 6) / max(h, w)
    nw, nh = max(1, round(w * esc)), max(1, round(h * esc))
    peq = cv2.resize(rgba, (nw, nh), interpolation=cv2.INTER_AREA)
    tela = np.zeros((tam, tam, 4), np.uint8)
    tela[(tam - nh) // 2:(tam - nh) // 2 + nh, (tam - nw) // 2:(tam - nw) // 2 + nw] = peq
    cv2.imwrite(f"{out}/{nome}.png", tela)
print("ok")
