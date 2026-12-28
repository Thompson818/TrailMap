"""Regression checks for the supplied single-page CalTopo fixtures (requires pypdf)."""
from pathlib import Path
from pypdf import PdfReader

root = Path(__file__).resolve().parents[1]
for name in ("Bear Lake.pdf", "10T41.pdf"):
    reader = PdfReader(root / "TrailMap" / "Samples" / name)
    assert len(reader.pages) == 1
    page = reader.pages[0]
    viewport = page["/VP"][0].get_object()
    measure = viewport["/Measure"]
    assert measure["/Subtype"] == "/GEO"
    box = list(map(float, viewport["/BBox"]))
    x0, x1 = sorted((box[0], box[2]))
    y0, y1 = sorted((box[1], box[3]))
    assert 0 <= x0 < x1 <= float(page.mediabox.width)
    assert 0 <= y0 < y1 <= float(page.mediabox.height)
    local = list(map(float, measure["/LPTS"]))
    ground = list(map(float, measure["/GPTS"]))
    assert len(local) == len(ground) >= 8
    a, b, c = [local[i:i+2] for i in (0, 2, 4)]
    dx1, dy1 = b[0]-a[0], b[1]-a[1]
    dx2, dy2 = c[0]-a[0], c[1]-a[1]
    det = dx1*dy2-dx2*dy1
    assert abs(det) > 1e-10
    for axis in (0, 1):
        g0 = ground[axis]
        d1, d2 = ground[2+axis]-g0, ground[4+axis]-g0
        gx, gy = (d1*dy2-d2*dy1)/det, (dx1*d2-dx2*d1)/det
        for i in range(0, len(local), 2):
            predicted = g0+gx*(local[i]-a[0])+gy*(local[i+1]-a[1])
            assert abs(predicted-ground[i+axis]) < 0.0001
    print(f"PASS {name}: viewport, bounds, control points, affine residual")
