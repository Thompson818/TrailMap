"""Run with python3 data-pipeline/test_terrain_projection.py."""
import unittest

import numpy as np

from build_terrain_from_terrarium import lonlat_grid, sample_mosaic


class TerrainProjectionTest(unittest.TestCase):
    def test_pixel_centers_round_trip_through_web_mercator(self):
        for zoom, x, y in [(8, 47, 88), (12, 750, 1414)]:
            _, lat = lonlat_grid(zoom, x, y, 256)
            mercator = np.arcsinh(np.tan(np.radians(lat[:, 0])))
            tile_y = (1.0 - mercator / np.pi) * (1 << zoom) / 2.0
            np.testing.assert_allclose(tile_y, y + (np.arange(256) + 0.5) / 256, atol=1e-10, rtol=0)

    def test_bilinear_sampling_preserves_a_ramp_in_projected_space(self):
        lons = np.linspace(-115.0, -112.0, 257)
        projected_rows = np.linspace(0.92, 1.02, 257)
        lats = np.degrees(np.arctan(np.sinh(projected_rows)))
        elevation = 100_000 * (projected_rows[:, None] - projected_rows[0]) + lons[None, :]

        sample_lon = np.array([[-114.5, -113.8, -112.5, -111.9]])
        sample_row = np.array([[0.93, 0.97, 1.01, 0.95]])
        sample_lat = np.degrees(np.arctan(np.sinh(sample_row)))
        result = sample_mosaic(sample_lon, sample_lat, lons, lats, elevation)
        expected = 100_000 * (sample_row - projected_rows[0]) + sample_lon
        np.testing.assert_allclose(result[:, :3], expected[:, :3], atol=1e-8, rtol=0)
        self.assertTrue(np.isnan(result[0, 3]))


if __name__ == "__main__":
    unittest.main()
