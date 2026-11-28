# blender -b --python montage.py -- OUT.png A1 B1 A2 B2 ...  (pairs side by side, rows; scaled to 480 wide)
import bpy, sys, numpy as np
a = sys.argv[sys.argv.index("--") + 1:]
out, files = a[0], a[1:]
def load(p, w=480):
    im = bpy.data.images.load(p); W, H = im.size
    px = np.array(im.pixels[:], dtype=np.float32).reshape(H, W, 4)
    step = W // w
    return px[::step, ::step][: H // step, :w]
tiles = [load(p) for p in files]
rows = [np.concatenate(tiles[i:i + 2], axis=1) for i in range(0, len(tiles), 2)]
grid = np.concatenate(rows[::-1], axis=0)
H, W = grid.shape[:2]
img = bpy.data.images.new("m", W, H); img.pixels = grid.ravel(); img.filepath_raw = out; img.file_format = "PNG"; img.save()
