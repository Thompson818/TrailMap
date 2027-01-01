"""Lightweight Washington ultralight builder tests.

Run from the repository root or data-pipeline directory with:
    python -m unittest data-pipeline/test_washington_ultralight.py

The extraction test uses pyosmium and shapely when available. It writes only
small synthetic fixtures; it never downloads the statewide Geofabrik or
Mapterhorn inputs.
"""
from __future__ import annotations

import gzip
import io
import json
import sqlite3
import struct
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile
from contextlib import closing
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_washington_ultralight as builder

ROOT = Path(__file__).resolve().parent
SCRIPT = ROOT / 'build_washington_ultralight.py'
BOUNDARY = ROOT / 'boundary-sources' / 'washington-ultralight-state-census-2026.geojson'

try:
    import osmium  # noqa: F401
    import shapely  # noqa: F401
    HAVE_OSM_DEPS = True
except ImportError:
    HAVE_OSM_DEPS = False

try:
    import contourpy  # noqa: F401
    import numpy as np
    from PIL import Image
    HAVE_CONTOUR_DEPS = HAVE_OSM_DEPS
except ImportError:
    np = None
    Image = None
    HAVE_CONTOUR_DEPS = False


try:
    import geojson2vt  # noqa: F401
    import vt2pbf
    HAVE_VECTOR_DEPS = HAVE_OSM_DEPS
except ImportError:
    HAVE_VECTOR_DEPS = False


SYNTHETIC_OSM = """<?xml version='1.0' encoding='UTF-8'?>
<osm version="0.6" generator="trailmap-test">
  <node id="1" lat="47.6062" lon="-122.3321">
    <tag k="amenity" v="fast_food"/>
    <tag k="cuisine" v="mexican"/>
    <tag k="name" v="Taco Bell"/>
    <tag k="brand" v="Taco Bell"/>
    <tag k="brand:wikidata" v="Q752941"/>
  </node>
  <node id="2" lat="46.8529" lon="-121.7604">
    <tag k="natural" v="volcano"/>
    <tag k="name" v="Mount Rainier"/>
    <tag k="ele" v="4392"/>
  </node>
  <node id="10" lat="47.6000" lon="-122.3300"/>
  <node id="11" lat="47.6050" lon="-122.3200"/>
  <node id="12" lat="47.6100" lon="-122.3100"/>
  <way id="100">
    <nd ref="10"/><nd ref="11"/><nd ref="12"/>
    <tag k="highway" v="path"/>
    <tag k="name" v="Synthetic Test Trail"/>
  </way>
  <node id="20" lat="47.6200" lon="-122.3400"/>
  <node id="21" lat="47.6200" lon="-122.3350"/>
  <node id="22" lat="47.6250" lon="-122.3350"/>
  <node id="23" lat="47.6250" lon="-122.3400"/>
  <way id="101">
    <nd ref="20"/><nd ref="21"/><nd ref="22"/><nd ref="23"/><nd ref="20"/>
    <tag k="natural" v="water"/>
    <tag k="water" v="lake"/>
    <tag k="name" v="Synthetic Test Lake"/>
  </way>
  <node id="30" lat="47.6100" lon="-122.3500"/>
  <node id="31" lat="47.6100" lon="-122.3480"/>
  <node id="32" lat="47.6120" lon="-122.3480"/>
  <node id="33" lat="47.6120" lon="-122.3500"/>
  <way id="102">
    <nd ref="30"/><nd ref="31"/><nd ref="32"/><nd ref="33"/><nd ref="30"/>
    <tag k="amenity" v="fast_food"/>
    <tag k="name" v="Taco Bell"/>
    <tag k="brand" v="Taco Bell"/>
  </way>
  <node id="40" lat="47.6300" lon="-122.3600"/>
  <node id="41" lat="47.6300" lon="-122.3500"/>
  <node id="42" lat="47.6400" lon="-122.3500"/>
  <node id="43" lat="47.6400" lon="-122.3600"/>
  <way id="110"><nd ref="40"/><nd ref="41"/><nd ref="42"/></way>
  <way id="111"><nd ref="42"/><nd ref="43"/><nd ref="40"/></way>
  <relation id="200">
    <member type="way" ref="110" role="outer"/>
    <member type="way" ref="111" role="outer"/>
    <tag k="type" v="multipolygon"/>
    <tag k="natural" v="water"/>
    <tag k="water" v="lake"/>
    <tag k="name" v="Synthetic Relation Lake"/>
  </relation>
</osm>
"""


def read_jsonl(path: Path) -> list[dict]:
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]


def mvt_ring_signed_areas(encoded) -> list[int]:
    commands = iter(encoded)
    x = y = 0
    areas, ring = [], []
    for command in commands:
        operation, count = command & 7, command >> 3
        if operation in (1, 2):  # MoveTo / LineTo
            for _ in range(count):
                dx, dy = next(commands), next(commands)
                x += (dx >> 1) ^ -(dx & 1)
                y += (dy >> 1) ^ -(dy & 1)
                ring.append((x, y))
        elif operation == 7:  # ClosePath
            areas.append(sum(ax * by - ay * bx for (ax, ay), (bx, by) in zip(ring, ring[1:] + ring[:1])))
            ring = []
        else:
            raise ValueError(f'Unexpected polygon command {command}')
    return areas


def mvt_feature_tags(layer, feature) -> dict:
    def scalar(value):
        fields = value.ListFields()
        return fields[0][1] if fields else None

    return {
        layer.keys[feature.tags[index]]: scalar(layer.values[feature.tags[index + 1]])
        for index in range(0, len(feature.tags), 2)
    }


def write_orientation_osm(path: Path) -> None:
    document = ET.Element('osm', version='0.6')
    nodes, ways, relations = [], [], []

    def tags(element, values):
        for key, value in values.items():
            ET.SubElement(element, 'tag', k=key, v=value)

    def nodes_for(coordinates):
        refs = []
        for lon, lat in coordinates:
            refs.append(str(len(nodes) + 1))
            nodes.append(ET.Element('node', id=refs[-1], lon=str(lon), lat=str(lat)))
        return refs

    def way(refs, **values):
        identifier = str(100 + len(ways))
        element = ET.Element('way', id=identifier)
        ways.append(element)
        for ref in refs:
            ET.SubElement(element, 'nd', ref=ref)
        tags(element, values)
        return identifier

    def rectangle(west, south, east, north):
        refs = nodes_for([(west, south), (east, south), (east, north), (west, north)])
        return refs + refs[:1]

    def relation(members, **values):
        element = ET.Element('relation', id=str(200 + len(relations)))
        relations.append(element)
        for ref, role in members:
            ET.SubElement(element, 'member', type='way', ref=ref, role=role)
        tags(element, values)

    outer = rectangle(-122.86, 47.12, -122.68, 47.25)
    relation([
        (way(outer[:3]), 'outer'),
        (way(outer[2:]), 'outer'),
        (way(rectangle(-122.82, 47.15, -122.79, 47.19)), 'inner'),
        (way(rectangle(-122.62, 47.17, -122.36, 47.24)), 'outer'),
    ], type='boundary', boundary='national_park', name='Synthetic National Park', protect_class='2')
    way(rectangle(-122.64, 47.30, -122.60, 47.34),
        boundary='protected_area', name='Synthetic Protected Area', landuse='forest')
    way(rectangle(-122.75, 47.27, -122.744, 47.276), boundary='protected_area')
    way(rectangle(-122.75, 47.31, -122.68, 47.36),
        boundary='administrative', admin_level='6', name='Synthetic County')
    way(rectangle(-122.68, 47.26, -122.61, 47.29), leisure='park', name='Synthetic Local Park')
    way(rectangle(-122.58, 47.27, -122.52, 47.30), natural='water', name='Synthetic Lake')
    nodes_for([(-122.5, 47.18)])
    tags(nodes[-1], {'name': 'Synthetic City', 'place': 'city'})

    roads = {}
    for index, (name, ref) in enumerate([
        ('Mainline', 'I 5'), ('Business Loop', 'I 5 Bus'), ('Idaho Road', 'ID 5'),
        ('Unverified', 'I 9'),
    ]):
        refs = nodes_for([(-122.87, 47.10 + index * 0.02), (-122.43, 47.16 + index * 0.02)])
        roads[name] = way(refs, highway='motorway', ref=ref, name=name)

    relation([(roads['Mainline'], ''), (roads['Idaho Road'], '')],
             type='route', route='road', network='US:ID')
    relation([(roads['Mainline'], ''), (roads['Business Loop'], '')],
             type='route', route='road', network='US:I:Business:Loop')
    relation([(roads['Mainline'], 'forward')], type='route', route='road', network='US:I')
    relation([(roads['Unverified'], '')], type='route', route='hiking', network='US:I')

    document.extend(nodes + ways + relations)
    ET.ElementTree(document).write(path)


def encode_varint(value: int) -> bytes:
    output = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            output.append(byte | 0x80)
        else:
            output.append(byte)
            return bytes(output)


def encode_pmtiles_directory(entries: list[tuple[int, int, int, int]]) -> bytes:
    """Encode (tile_id, offset, length, run_length) for a tiny test archive."""
    output = bytearray(encode_varint(len(entries)))
    last = 0
    for tile_id, _offset, _length, _run in entries:
        output += encode_varint(tile_id - last)
        last = tile_id
    for _tile_id, _offset, _length, run in entries:
        output += encode_varint(run)
    for _tile_id, _offset, length, _run in entries:
        output += encode_varint(length)
    next_byte = 0
    for index, (_tile_id, offset, length, _run) in enumerate(entries):
        if index > 0 and offset == next_byte:
            output += encode_varint(0)
        else:
            output += encode_varint(offset + 1)
        next_byte = offset + length
    return bytes(output)


def write_test_pmtiles(path: Path, zoom: int, x: int, y: int, tile_data: bytes) -> None:
    entries = [(builder.zxy_to_tileid(zoom, x, y), 0, len(tile_data), 1)]
    root = gzip.compress(encode_pmtiles_directory(entries))
    metadata = gzip.compress(b'{"encoding":"terrarium"}')
    header_length = 127
    root_offset = header_length
    metadata_offset = root_offset + len(root)
    leaf_offset = metadata_offset + len(metadata)
    tile_offset = leaf_offset
    header = bytearray(header_length)
    header[:7] = b'PMTiles'
    header[7] = 3
    for position, value in enumerate((root_offset, len(root), metadata_offset, len(metadata),
                                      leaf_offset, 0, tile_offset, len(tile_data),
                                      1, 1, 1)):
        struct.pack_into('<Q', header, 8 + position * 8, value)
    header[96] = 1  # clustered
    header[97] = 2  # gzip internal compression
    header[98] = 1  # no outer tile compression; WebP is already compressed
    header[99] = 4  # WebP
    header[100] = zoom
    header[101] = zoom
    path.write_bytes(bytes(header) + root + metadata + tile_data)


def encode_terrarium_webp(elevation) -> bytes:
    scaled = np.floor((elevation + 32768.0) * 256.0 + 0.5).astype(np.uint32)
    rgb = np.zeros(elevation.shape + (3,), dtype=np.uint8)
    rgb[:, :, 0] = (scaled // 65536) & 0xFF
    rgb[:, :, 1] = (scaled // 256) & 0xFF
    rgb[:, :, 2] = scaled & 0xFF
    output = io.BytesIO()
    Image.fromarray(rgb, 'RGB').save(output, format='WEBP', lossless=True)
    return output.getvalue()


class ClassificationTest(unittest.TestCase):
    def test_taco_bell_detection_uses_wikidata_and_brand_fallback(self):
        self.assertTrue(builder.is_taco_bell({'brand:wikidata': 'Q752941'}))
        self.assertTrue(builder.is_taco_bell({'brand': 'Taco Bell', 'amenity': 'fast_food'}))
        self.assertTrue(builder.is_taco_bell({'name': 'Taco Bell Cantina', 'amenity': 'restaurant'}))
        self.assertFalse(builder.is_taco_bell({'name': 'Taco Time', 'amenity': 'fast_food'}))
        self.assertEqual(builder.poi_class({'brand': 'Taco Bell', 'amenity': 'fast_food'}), 'taco_bell')

    def test_volcano_is_a_searchable_peak(self):
        self.assertEqual(builder.poi_class({'natural': 'volcano', 'name': 'Mount Rainier'}), 'peak')

    def test_major_peak_minzoom_uses_real_elevation_not_names(self):
        self.assertEqual(builder.place_minzoom({'ele': '4392', 'natural': 'volcano'}, 'peak'), 5)
        self.assertEqual(builder.place_minzoom({'ele': '3286', 'natural': 'volcano'}, 'peak'), 6)
        self.assertEqual(builder.place_minzoom({'ele': '2430', 'natural': 'peak'}, 'peak'), 8)
        self.assertEqual(builder.place_minzoom({'natural': 'volcano'}, 'peak'), 8)
        self.assertEqual(builder.place_minzoom({'ele': '1200', 'natural': 'peak'}, 'peak'), 10)

    def test_puget_sound_style_strait_is_water(self):
        self.assertTrue(builder.is_water_area({'natural': 'strait', 'name': 'Puget Sound', 'type': 'multipolygon'}))

    def test_highway_links_and_living_streets_are_included(self):
        self.assertTrue(builder.include_transport({'highway': 'motorway_link'}))
        self.assertEqual(builder.transport_minzoom({'highway': 'motorway_link'}), 7)
        self.assertTrue(builder.include_transport({'highway': 'living_street'}))

    def test_urban_and_private_noise_is_excluded(self):
        self.assertFalse(builder.include_transport({'highway': 'footway', 'footway': 'sidewalk'}))
        self.assertFalse(builder.include_transport({'highway': 'service', 'service': 'driveway'}))
        self.assertFalse(builder.include_transport({'highway': 'path', 'access': 'private'}))
        self.assertTrue(builder.include_transport({'highway': 'path', 'access': 'private', 'foot': 'yes'}))


class ProfileContractTest(unittest.TestCase):
    def test_orientation_boundary_and_interstate_contract_is_explicit(self):
        profile = builder.load_json(ROOT / 'washington-ultralight-profile.json')
        transportation = profile['layers']['transportation']
        self.assertIn('network', transportation['keepProperties'])
        self.assertIn('interstate', transportation['keepProperties'])

        boundary = profile['layers']['boundary']
        self.assertEqual(boundary['keep'], ['boundary=national_park', 'boundary=protected_area'])
        self.assertIn('pinned US Census TIGERweb', boundary['source'])
        self.assertIn('kind=state_boundary', boundary['stateOutline'])
        self.assertFalse(any(
            'standalone Washington state-outline vector line' in item
            for item in profile['layers']['omitted']
        ))
        self.assertIn('OSM boundary=administrative county/city and other substate administrative polygons', boundary['drop'])

        rules = boundary['minzoomRules']
        national = {'boundary': 'national_park', 'name': 'Contract Park'}
        protected = {'boundary': 'protected_area', 'name': 'Contract Protected Area'}
        self.assertEqual(builder.protected_boundary_minzoom(national, 0.002),
                         rules['nationalParkBBoxOver0.001SquareDegrees'])
        self.assertEqual(builder.protected_boundary_minzoom(national, 0.0002),
                         rules['nationalParkBBoxOver0.0001SquareDegrees'])
        self.assertEqual(builder.protected_boundary_minzoom(national, 0.00001),
                         rules['namedNationalParkBBoxOver0.000005SquareDegrees'])
        self.assertEqual(builder.protected_boundary_minzoom(protected, 0.02),
                         rules['protectedAreaBBoxOver0.01SquareDegrees'])
        self.assertEqual(builder.protected_boundary_minzoom(protected, 0.002),
                         rules['protectedAreaBBoxOver0.001SquareDegrees'])
        self.assertEqual(builder.protected_boundary_minzoom(protected, 0.0002),
                         rules['namedProtectedAreaBBoxOver0.0001SquareDegrees'])
        self.assertIsNone(builder.protected_boundary_minzoom({'boundary': 'protected_area'}, 0.00001))
        self.assertEqual(builder.protected_boundary_minzoom(
            {'boundary': 'protected_area', 'protect_class': '2', 'name': 'IUCN II National Park'}, 0.002), 5)
        self.assertEqual(builder.protected_boundary_minzoom(
            {'boundary': 'protected_area', 'protect_class': '2', 'name': 'Contract State Park'}, 0.002), 9)
        self.assertIsNone(builder.orientation_boundary_kind({'boundary': 'administrative', 'admin_level': '4'}))


class BoundaryTest(unittest.TestCase):
    @unittest.skipUnless(HAVE_OSM_DEPS, 'requires shapely')
    def test_census_boundary_is_valid_and_fits_ios_footprint_limit(self):
        shape, original = builder.load_boundary(BOUNDARY)
        self.assertFalse(shape.is_empty)
        self.assertTrue(shape.is_valid)
        footprint = builder.footprint_multipolygon(original)
        self.assertEqual(footprint['type'], 'MultiPolygon')
        self.assertLessEqual(builder.count_footprint_points(footprint), 12_000)

    @unittest.skipUnless(HAVE_OSM_DEPS, 'requires shapely')
    def test_boundary_staging_does_not_round_away_small_rings(self):
        from shapely.geometry import Polygon, box, mapping, shape

        polygon = Polygon([(0, 0), (1, 0), (1, 1), (0, 1), (0, 0)],
                          holes=[[(0.2, 0.2), (0.4, 0.2), (0.4, 0.200001), (0.2, 0.200001), (0.2, 0.2)]])
        feature = {'geometry': mapping(polygon)}
        staged = builder.clip_feature_to_shape(feature, box(0, 0, 0.5, 1), preserve_polygon=True)
        clipped = shape(staged['geometry'])
        self.assertTrue(clipped.is_valid)
        self.assertEqual(len(clipped.interiors), 1)


class PMTilesReaderTest(unittest.TestCase):
    def test_hilbert_tile_ids_match_specification_examples(self):
        examples = {
            (0, 0, 0): 0,
            (1, 0, 0): 1,
            (1, 0, 1): 2,
            (1, 1, 1): 3,
            (1, 1, 0): 4,
            (2, 0, 0): 5,
            (12, 3423, 1763): 19078479,
        }
        for coordinate, expected in examples.items():
            self.assertEqual(builder.zxy_to_tileid(*coordinate), expected)

    @unittest.skipUnless(HAVE_CONTOUR_DEPS, 'requires numpy, pillow, contourpy, and shapely')
    def test_local_pmtiles_reader_and_contour_generation(self):
        zoom = 11
        x, y = builder.tile_xy(-122.3321, 47.6062, zoom)
        columns = np.arange(512, dtype=np.float32)[None, :]
        elevation = 500.0 + columns / 511.0 * 400.0
        elevation = np.repeat(elevation, 512, axis=0)
        tile_data = encode_terrarium_webp(elevation)
        with tempfile.TemporaryDirectory() as temporary:
            archive = Path(temporary) / 'synthetic-terrain.pmtiles'
            write_test_pmtiles(archive, zoom, x, y, tile_data)
            state_shape, _ = builder.load_boundary(BOUNDARY)
            with builder.PMTilesReader(archive) as reader:
                self.assertEqual(reader.maxzoom, zoom)
                self.assertTrue(reader.has_tile(zoom, x, y))
                self.assertEqual(reader.tile(zoom, x, y), tile_data)
                self.assertEqual(reader.metadata()['encoding'], 'terrarium')
                features = builder.process_contour_tile(
                    reader, zoom, x, y, state_shape, interval=50.0,
                    minor_minzoom=13, index_minzoom=11, minimum_length_m=50.0,
                )
        elevations = {feature['properties']['elevation_m'] for feature in features}
        self.assertTrue({550, 600, 650, 700, 750, 800, 850}.issubset(elevations))
        self.assertTrue(all(feature['geometry']['type'] == 'LineString' for feature in features))
        self.assertTrue(any(feature['properties']['index'] for feature in features))
        contour_550 = next(feature for feature in features if feature['properties']['elevation_m'] == 550)
        mean_lon = sum(point[0] for point in contour_550['geometry']['coordinates']) / len(contour_550['geometry']['coordinates'])
        west, south, east, north = builder.tile_bounds(zoom, x, y)
        expected_lon = west + (east - west) * ((550.0 - 500.0) / 400.0)
        self.assertAlmostEqual(mean_lon, expected_lon, delta=(east - west) * 0.03)


@unittest.skipUnless(HAVE_OSM_DEPS, 'requires osmium and shapely')
class SyntheticExtractTest(unittest.TestCase):
    def test_small_osm_fixture_extracts_expected_layers_and_places(self):
        with tempfile.TemporaryDirectory() as temporary:
            temp = Path(temporary)
            osm_path = temp / 'synthetic.osm'
            osm_path.write_text(SYNTHETIC_OSM)
            output = temp / 'out'
            extract = subprocess.run(
                [sys.executable, str(SCRIPT), 'extract-osm', '--osm', str(osm_path), '--output', str(output)],
                cwd=ROOT, text=True, capture_output=True,
            )
            self.assertEqual(extract.returncode, 0, extract.stdout + extract.stderr)

            self.assertEqual(read_jsonl(output / 'work' / 'boundary.geojsonl'), [])
            places = read_jsonl(output / 'work' / 'place.geojsonl')
            taco_places = [row for row in places if row['properties'].get('poi_class') == 'taco_bell']
            self.assertEqual(len(taco_places), 2)
            self.assertTrue(all(row['geometry']['type'] == 'Point' for row in taco_places))
            self.assertTrue(any(row['properties'].get('name') == 'Mount Rainier' and
                                row['properties'].get('poi_class') == 'peak' for row in places))

            transportation = read_jsonl(output / 'work' / 'transportation.geojsonl')
            self.assertTrue(any(row['properties'].get('name') == 'Synthetic Test Trail' and
                                row['tippecanoe']['minzoom'] == 10 for row in transportation))

            water = read_jsonl(output / 'work' / 'water.geojsonl')
            lakes = [row for row in water if row['properties'].get('name') == 'Synthetic Test Lake']
            self.assertEqual(len(lakes), 1, 'closed OSM ways must not be emitted as both ways and assembled areas')
            self.assertIn(lakes[0]['geometry']['type'], ('Polygon', 'MultiPolygon'))
            relation_lakes = [row for row in water if row['properties'].get('name') == 'Synthetic Relation Lake']
            self.assertEqual(len(relation_lakes), 1, 'split outer ways must be assembled through the multipolygon Area path')
            self.assertIn(relation_lakes[0]['geometry']['type'], ('Polygon', 'MultiPolygon'))

            candidates = read_jsonl(output / 'work' / 'places-candidates.jsonl')
            self.assertTrue(any(row['name'] == 'Taco Bell' and row['kind'] == 'taco_bell' for row in candidates))

            sqlite_path = output / 'places.sqlite'
            build = subprocess.run(
                [sys.executable, str(SCRIPT), 'places', '--output', str(output), '--places', str(sqlite_path)],
                cwd=ROOT, text=True, capture_output=True,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            db = sqlite3.connect(sqlite_path)
            try:
                columns = [row[1] for row in db.execute('PRAGMA table_info(places)')]
                self.assertEqual(columns, ['id', 'name', 'normalized', 'lon', 'lat'])
                taco_count = db.execute(
                    "SELECT COUNT(*) FROM places JOIN place_categories ON places.id=place_categories.place_id WHERE kind='taco_bell'"
                ).fetchone()[0]
                self.assertEqual(taco_count, 2)
                self.assertEqual(db.execute('PRAGMA quick_check').fetchone()[0], 'ok')
            finally:
                db.close()


@unittest.skipUnless(HAVE_OSM_DEPS, 'requires osmium and shapely')
class OrientationExtractTest(unittest.TestCase):
    def setUp(self):
        from shapely.geometry import box, mapping

        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        temp = Path(temporary.name)
        osm_path = temp / 'orientation.osm'
        write_orientation_osm(osm_path)
        self.output = temp / 'out'
        self.state_shape = box(-122.9, 47.08, -122.4, 47.4)
        boundary = temp / 'mask.geojson'
        builder.write_json(boundary, mapping(self.state_shape))
        extract = subprocess.run(
            [sys.executable, str(SCRIPT), 'extract-osm', '--osm', str(osm_path),
             '--output', str(self.output), '--boundary', str(boundary)],
            cwd=ROOT, text=True, capture_output=True,
        )
        self.assertEqual(extract.returncode, 0, extract.stdout + extract.stderr)
        self.work = self.output / 'work'
        profile = builder.load_json(builder.DEFAULT_PROFILE)
        profile['coverage']['bounds'] = self.state_shape.bounds
        profile['zooms']['base'] = {'min': 5, 'max': 9}
        profile_path = temp / 'profile.json'
        builder.write_json(profile_path, profile)
        self.tile_args = SimpleNamespace(
            output=self.output, profile=profile_path, boundary=boundary, vector_workers=1,
            tippecanoe='tippecanoe', pmtiles='pmtiles', vector_tiler='python',
        )

    @staticmethod
    def stub_convert(_executable, _mbtiles, archive):
        archive.touch()

    def test_osm_boundary_preserves_source_tags_holes_and_parts(self):
        from shapely.geometry import Point, shape

        features = {row['properties']['name']: row for row in read_jsonl(self.work / 'boundary.geojsonl')}
        self.assertEqual(set(features), {'Synthetic National Park', 'Synthetic Protected Area', 'Washington'})
        state = features['Washington']
        self.assertEqual(state['properties']['kind'], 'state_boundary')
        self.assertEqual(state['properties']['admin_level'], '4')
        self.assertEqual(state['tippecanoe'], {'minzoom': 5})
        self.assertIn(state['geometry']['type'], ('LineString', 'MultiLineString'))
        park = features['Synthetic National Park']
        self.assertEqual(park['properties'], {
            'name': 'Synthetic National Park', 'boundary': 'national_park',
            'kind': 'national_park', 'protect_class': '2', 'label': '1',
        })
        self.assertEqual(park['tippecanoe'], {'minzoom': 5})
        polygon = shape(park['geometry'])
        self.assertTrue(polygon.is_valid)
        self.assertEqual(polygon.geom_type, 'MultiPolygon')
        self.assertEqual(len(polygon.geoms), 2)
        self.assertEqual(sum(len(part.interiors) for part in polygon.geoms), 1)
        self.assertFalse(polygon.covers(Point(-122.80, 47.17)))
        self.assertTrue(self.state_shape.covers(polygon))
        self.assertAlmostEqual(polygon.bounds[2], self.state_shape.bounds[2])
        protected = features['Synthetic Protected Area']
        self.assertEqual(protected['properties'], {
            'name': 'Synthetic Protected Area', 'boundary': 'protected_area',
            'kind': 'protected_area', 'label': '1',
        })
        self.assertEqual(protected['tippecanoe'], {'minzoom': 9})
        self.assertEqual(builder.load_json(self.output / 'washington-ultralight-extract-report.json')['boundary'], 3)
        self.assertIn('Synthetic Protected Area',
                      {row['properties']['name'] for row in read_jsonl(self.work / 'landcover.geojsonl')})

    def test_road_relations_distinguish_interstate_from_idaho(self):
        features = read_jsonl(self.work / 'transportation.geojsonl')
        roads = {row['properties']['name']: row['properties'] for row in features}
        self.assertEqual(len(features), 4, 'route members must not be emitted as duplicate ways')
        self.assertEqual((roads['Mainline']['network'], roads['Mainline']['interstate']), ('US:I', '1'))
        self.assertEqual(roads['Mainline']['ref'], 'I 5')
        self.assertEqual((roads['Business Loop']['network'], roads['Business Loop']['interstate']),
                         ('US:I:Business:Loop', '1'))
        self.assertEqual(roads['Idaho Road']['network'], 'US:ID')
        self.assertNotIn('interstate', roads['Idaho Road'])
        self.assertNotIn('network', roads['Unverified'])
        self.assertNotIn('interstate', roads['Unverified'])

    @unittest.skipUnless(HAVE_VECTOR_DEPS, 'requires native Python vector tiler dependencies')
    def test_native_base_tiles_include_boundaries_and_osm_attribution(self):
        with patch.object(builder, 'convert_mbtiles_to_pmtiles', side_effect=self.stub_convert):
            self.assertEqual(builder.cmd_tile_base(self.tile_args), 0)
        with closing(sqlite3.connect(self.output / 'washington-ultralight-base.mbtiles')) as db:
            metadata = dict(db.execute('SELECT name, value FROM metadata'))
            tiles = db.execute('SELECT tile_data FROM tiles').fetchall()
        self.assertEqual(metadata['attribution'], 'Map data \N{COPYRIGHT SIGN} OpenStreetMap contributors')
        layers = {layer['id']: layer['fields'] for layer in json.loads(metadata['json'])['vector_layers']}
        self.assertEqual(layers['boundary']['protect_class'], 'String')
        self.assertEqual(layers['transportation']['interstate'], 'String')
        park_polygons = []
        boundary_rows = {}
        transportation_rows = {}
        for (data,) in tiles:
            for layer in vt2pbf.parse_from_string(gzip.decompress(data)).layers:
                if layer.name == 'boundary':
                    park_polygons.extend(f for f in layer.features if f.type == 3)
                    for feature in layer.features:
                        props = mvt_feature_tags(layer, feature)
                        boundary_rows[props.get('name')] = props
                elif layer.name == 'transportation':
                    for feature in layer.features:
                        props = mvt_feature_tags(layer, feature)
                        transportation_rows[props.get('name')] = props
        self.assertTrue(park_polygons)
        self.assertEqual(set(boundary_rows), {'Synthetic National Park', 'Synthetic Protected Area', 'Washington'})
        self.assertEqual(boundary_rows['Washington']['kind'], 'state_boundary')
        self.assertEqual(boundary_rows['Synthetic National Park']['kind'], 'national_park')
        self.assertEqual(boundary_rows['Synthetic National Park']['protect_class'], '2')
        self.assertEqual(boundary_rows['Synthetic Protected Area']['kind'], 'protected_area')
        self.assertEqual((transportation_rows['Mainline']['network'], transportation_rows['Mainline']['interstate']), ('US:I', '1'))
        self.assertEqual((transportation_rows['Business Loop']['network'], transportation_rows['Business Loop']['interstate']),
                         ('US:I:Business:Loop', '1'))
        self.assertEqual(transportation_rows['Idaho Road']['network'], 'US:ID')
        self.assertNotIn('interstate', transportation_rows['Idaho Road'])
        windings = [[area > 0 for area in mvt_ring_signed_areas(f.geometry) if area != 0] for f in park_polygons]
        self.assertIn([True, False, True], windings, 'MVT must retain two outer rings and one oppositely wound hole')

    def test_boundary_layer_is_optional_for_both_tile_commands(self):
        boundary = self.work / 'boundary.geojsonl'
        for presence in ('present', 'empty', 'missing'):
            if presence == 'empty':
                boundary.write_text('')
            elif presence == 'missing':
                boundary.unlink()
            with self.subTest(boundary=presence), patch.object(
                builder, 'convert_mbtiles_to_pmtiles', side_effect=self.stub_convert,
            ):
                self.tile_args.vector_tiler = 'python'
                with patch.object(builder, 'build_python_vector_mbtiles') as build:
                    self.assertEqual(builder.cmd_tile_base(self.tile_args), 0)
                layers = build.call_args.args[0]
                metadata = json.loads(build.call_args.args[7]['json'])['vector_layers']
                expected = set(builder.REQUIRED_BASE_LAYERS)
                if presence == 'present':
                    expected.add('boundary')
                self.assertEqual(set(layers), expected)
                self.assertEqual({layer['id'] for layer in metadata}, expected)
                self.tile_args.vector_tiler = 'tippecanoe'
                with patch.object(builder.subprocess, 'run') as run:
                    self.assertEqual(builder.cmd_tile_base(self.tile_args), 0)
                command = run.call_args.args[0]
                options = [json.loads(option.split('=', 1)[1]) for option in command
                           if option.startswith('--named-layer=')]
                self.assertEqual({option['layer'] for option in options}, expected)


@unittest.skipUnless(HAVE_OSM_DEPS, 'requires shapely for footprint assembly')
class AssembleArchiveTest(unittest.TestCase):
    def test_assembled_archive_exactly_matches_declared_manifest_inventory(self):
        with tempfile.TemporaryDirectory() as temporary:
            staging = Path(temporary) / 'staging'
            staging.mkdir()
            payload_names = [
                'washington-ultralight-base.pmtiles',
                'washington-ultralight-terrain.pmtiles',
                'washington-ultralight-contours.pmtiles',
                'places.sqlite',
                'icon.png',
                'mapterhorn-attribution.json',
            ]
            for index, name in enumerate(payload_names):
                (staging / name).write_bytes((f'synthetic-{name}').encode() + bytes([index]))
            pack = staging / 'pack'
            assemble = subprocess.run(
                [sys.executable, str(SCRIPT), 'assemble', '--staging', str(staging), '--pack', str(pack),
                 '--revision', 'qa-washington-ultralight-r1'],
                cwd=ROOT, text=True, capture_output=True,
            )
            self.assertEqual(assemble.returncode, 0, assemble.stdout + assemble.stderr)
            manifest = json.loads((pack / 'manifest.json').read_text())
            self.assertEqual(manifest['packKind'], 'ultralight')
            terrain = next(item for item in manifest['artifacts'] if item['id'] == 'terrainTiles')
            self.assertEqual((terrain['minZoom'], terrain['maxZoom'], terrain['tileSize'], terrain['encoding']), (0, 11, 512, 'terrarium'))
            self.assertEqual(builder.count_footprint_points(manifest['footprint']), 7946)
            self.assertIn('mapterhorn-attribution.json', {item['filename'] for item in manifest['artifacts']})
            self.assertFalse((pack / 'catalog.json').exists(), 'build catalog must stay outside exact-inventory install packs')
            self.assertTrue((staging / 'washington-ultralight-pack-catalog.json').is_file())

            archive_path = staging / 'washington-ultralight.trailmappack'
            archive = subprocess.run(
                [sys.executable, str(SCRIPT), 'archive', '--pack', str(pack), '--output', str(archive_path)],
                cwd=ROOT, text=True, capture_output=True,
            )
            self.assertEqual(archive.returncode, 0, archive.stdout + archive.stderr)
            declared = {'manifest.json'} | {item['filename'] for item in manifest['artifacts']}
            with zipfile.ZipFile(archive_path) as zipped:
                self.assertEqual(set(zipped.namelist()), declared)


if __name__ == '__main__':
    unittest.main()
