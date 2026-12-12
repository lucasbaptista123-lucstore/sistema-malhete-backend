import cv2, sys
img = cv2.imread(sys.argv[1]); nome = sys.argv[2]
pts = [tuple(map(int, p.split(','))) for p in sys.argv[3:]]
tiles = []
for (x, y) in pts:
    c = img[max(0,y-150):y+150, max(0,x-150):x+150].copy()
    cv2.line(c, (150,0),(150,300),(0,0,255),1); cv2.line(c,(0,150),(300,150),(0,0,255),1)
    tiles.append(cv2.copyMakeBorder(c,2,2,2,2,cv2.BORDER_CONSTANT,value=(255,255,255)))
cv2.imwrite(nome, cv2.hconcat(tiles))
