# Cartography preview

Run from the workspace root:

```sh
python3 scripts/serve-tahoe-web.py --port 4175 --pack data-pipeline/build/tahoe-cartography
```

Open `http://127.0.0.1:4175/tahoe-cartography/`, not the planner at `/`.
The preview uses the candidate Tahoe basemap and the existing Glacier pack.
It does not install a new map in the planner or on iPhone.

## Rebuild the preview overlays

Use the existing Tahoe cartography and Glacier extraction caches. The
overlay generator requires Python with Shapely 2.x. Download the two
public boundary snapshots at build time only:

```sh
pack=data-pipeline/build/tahoe-cartography
curl -fGsS 'https://apps.fs.usda.gov/ArcX/rest/services/EDW/EDW_Wilderness_02/MapServer/0/query' \
  --data-urlencode "where=WILDERNESSNAME LIKE 'Desolation%'" \
  --data 'outFields=WILDERNESSNAME&outSR=4326&f=geojson&maxAllowableOffset=0.00005' \
  -o "$pack/desolation-usfs.geojson"
curl -fGsS 'https://services1.arcgis.com/fBc8EJBxQRMcHlei/ArcGIS/rest/services/NPS_Land_Resources_Division_Boundary_and_Tract_Data_Service/FeatureServer/2/query' \
  --data-urlencode "where=UNIT_CODE='GLAC'" \
  --data-urlencode 'outFields=UNIT_CODE,UNIT_NAME' \
  --data 'outSR=4326&f=geojson&maxAllowableOffset=0.00005' \
  -o "$pack/glacier-nps.geojson"
python3 data-pipeline/build_cartography_preview_features.py \
  --wilderness "$pack/desolation-usfs.geojson" --national-park "$pack/glacier-nps.geojson"
```

The two generated `cartography-*.json` files are served from the local pack.
They hold merged OpenStreetMap trail label lines, protected-area boundaries
from USGS PAD-US, USFS and NPS (plus local OSM parks), and searchable bundled
feature names and reference numbers. Unnamed facilities can be found by
type. A footprint seam is not an administrative boundary: clip the real
edges to coverage, not the polygons before taking their boundaries.

The flat map masks rendered pixels outside the advertised rectangle, even
when an edge tile has data on both sides. The 3D preview is restricted to
views well inside the rectangle; the flat-map mask does not cut an elevation
mesh. Neither mode modifies the elevation tiles.
