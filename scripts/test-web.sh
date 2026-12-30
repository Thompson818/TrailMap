#!/bin/sh
# Required local web regression checks; browser visual checks are recorded separately.
set -eu
cd "$(dirname "$0")/.."
node --check web/app.js
node --check web/src/services/elevation.js
node --test Tests/elevation-regression.cjs
node Tests/planner-workflow-audit.cjs

node --test Tests/map-layer-contract.cjs
node --test Tests/web-built-regions.cjs

python3 Tests/test_tahoe_water_ranking.py
"${TRAILMAP_PYTHON:-python3}" -m unittest Tests.test_poi_classification Tests.test_contour_pack_contract Tests.test_routes_pack_contract Tests.test_web_routes_api Tests.test_polygon_coverage Tests.test_region_graph_build Tests.test_route_recipe_repairs Tests.test_editorial_approval_extraction Tests.test_mbtiles_spatial_filter Tests.test_route_review_inputs -v

# Pack revisions also need the archive edge gate; ordinary web changes don't.
if [ "${TRAILMAP_CHECK_PACKS:-0}" = 1 ]; then
  "${TRAILMAP_PYTHON:-python3}" scripts/test-region-coverage.py
fi
