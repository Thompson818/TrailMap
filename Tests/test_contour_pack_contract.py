import hashlib
import json
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class ContourPackContractTest(unittest.TestCase):
    def _artifact(self, manifest_path, role):
        manifest = json.loads(manifest_path.read_text())
        artifact = next(item for item in manifest['artifacts'] if item['id'] == role)
        path = manifest_path.parent / artifact['filename']
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        self.assertEqual(path.stat().st_size, artifact['bytes'])
        self.assertEqual(digest, artifact['sha256'])
        self.assertEqual(artifact['coverage'], manifest['coverage'] if isinstance(manifest['coverage'], list)
                         else [manifest['coverage'][key] for key in ('west', 'south', 'east', 'north')])
        return manifest, artifact

    def test_tahoe_contours_cover_pack_and_match_manifest(self):
        manifest, artifact = self._artifact(ROOT / 'TrailMap/TahoeDevelopment/manifest.json', 'contours')
        self.assertEqual(artifact['coverage'], [-120.455, 38.71, -119.915, 39.15])
        self.assertEqual(artifact['sourceZoom'], 13)
        self.assertEqual(artifact['intervalMeters'], 20)
        self.assertFalse(artifact['required'])

    def test_glacier_contours_and_terrain_match_manifest(self):
        path = ROOT / 'TrailMap/GlacierNationalPark/manifest.json'
        manifest, contours = self._artifact(path, 'contours')
        _, terrain = self._artifact(path, 'terrainTiles')
        self.assertEqual(contours['coverage'], [-114.25, 48.4, -113.12, 49.02])
        self.assertEqual(contours['sourceLayer'], 'contour')
        self.assertEqual(contours['intervalMeters'], 20)
        self.assertEqual((contours['minZoom'], contours['maxZoom']), (10, 14))
        self.assertEqual(terrain['encoding'], 'terrarium')
        self.assertEqual((terrain['minZoom'], terrain['maxZoom']), (8, 12))
        self.assertEqual(terrain['sourceMaxZoom'], 13)
        self.assertFalse(contours['required'])
        self.assertFalse(terrain['required'])

    def test_full_resolution_glacier_contours_are_retained_as_candidate(self):
        candidate = ROOT / 'data-pipeline/build/glacier/glacier-contours-z8-15-full-resolution.pmtiles'
        self.assertTrue(candidate.is_file())
        self.assertGreater(candidate.stat().st_size, 30_000_000)

    def test_shipped_contour_metadata_has_expected_source_layer(self):
        # Glacier's staging catalog is a base-component output, not the
        # assembled manifest read for the bundled region.
        tahoe = json.loads((ROOT / 'TrailMap/TahoeDevelopment/catalog.json').read_text())['regions'][0]
        glacier = json.loads((ROOT / 'TrailMap/GlacierNationalPark/manifest.json').read_text())
        shipped = (
            (tahoe['components'], 'role', tahoe['bounds']),
            (glacier['artifacts'], 'id', glacier['coverage']),
        )
        for components, role_key, bounds in shipped:
            if isinstance(bounds, dict):
                bounds = [bounds[key] for key in ('west', 'south', 'east', 'north')]
            contour = next(component for component in components if component[role_key] == 'contours')
            self.assertEqual(contour['sourceLayer'], 'contour')
            self.assertEqual(contour['intervalMeters'], 20)
            self.assertEqual(contour['coverage'], bounds)


if __name__ == '__main__':
    unittest.main()
