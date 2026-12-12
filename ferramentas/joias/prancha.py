import cv2, numpy as np, sys, os, glob
pasta, saida = sys.argv[1], sys.argv[2]
arqs = sorted(glob.glob(f"{pasta}/*.png"))
cel = []
for f in arqs:
    im = cv2.imread(f, cv2.IMREAD_UNCHANGED).astype(np.float32)
    a = im[..., 3:4] / 255
    lados = []
    for bg in [(247, 245, 244), (43, 26, 20)]:
        b = np.full(im.shape[:2] + (3,), bg, np.float32)
        lados.append((im[..., :3] * a + b * (1 - a)).astype(np.uint8))
    c = cv2.hconcat(lados)
    c = cv2.copyMakeBorder(c, 0, 22, 0, 0, cv2.BORDER_CONSTANT, value=(255, 255, 255))
    cv2.putText(c, os.path.basename(f)[:-4], (4, c.shape[0] - 6), cv2.FONT_HERSHEY_SIMPLEX, 0.45, (0, 0, 0), 1)
    cel.append(cv2.copyMakeBorder(c, 3, 3, 3, 3, cv2.BORDER_CONSTANT, value=(200, 200, 200)))
cols = 4
while len(cel) % cols: cel.append(np.full_like(cel[0], 255))
linhas = [cv2.hconcat(cel[i:i + cols]) for i in range(0, len(cel), cols)]
cv2.imwrite(saida, cv2.vconcat(linhas))
