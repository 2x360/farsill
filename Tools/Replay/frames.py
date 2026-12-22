"""Feed synthetic pans from the included practice photo to the Swift tracker."""
import sys
from pathlib import Path
from PIL import Image

image = Image.open(Path(__file__).resolve().parents[2] / "Farsill/Lake.jpg").convert("L")
points = [
    (0.64, .757), (.655, .695), (.455, .85), (.23, .46), (.39, .662),
    (.62, .59), (.805, .65), (.86, .735), (.138, .432), (.46, .514),
]


def send(x, y, width, height):
    area = (int(x-width/2), int(y-height/2), int(x+width/2), int(y+height/2))
    frame = image.crop(area).resize((384, 512), Image.Resampling.LANCZOS)
    sys.stdout.buffer.write(frame.tobytes())


for i, (x, y) in enumerate(points):
    point = (x*image.width, y*image.height)
    w, h = 1320, 1760
    for j in range(19):
        remaining = 1-j/18
        px = .14 if i % 2 == 0 else .86
        py = .37 if i % 3 == 0 else .65
        send(point[0]+(.5-px)*remaining*w, point[1]+(.5-py)*remaining*h, w, h)
    # Simulate a 10-fold field of view change with a known registration error.
    send(point[0]+w*.004, point[1]-h*.003, w*.10, h*.10)
