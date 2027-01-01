#!/usr/bin/env python3
"""Assemble flat base-only TrailMap archives for the included-route review batch."""
import argparse
import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import zipfile

ROOT = Path(__file__).resolve().parents[1]
PACKS = ('TahoeDevelopment', 'GlacierNationalPark', 'YosemiteNationalPark')


def stage_pack(pack, output):
    manifest = json.loads((pack / 'manifest.json').read_text())
    if manifest['schemaVersion'] != 1:
        raise ValueError(f'{pack}: unsupported map schema')
    if isinstance(manifest['coverage'], list):
        manifest['coverage'] = dict(zip(('west', 'south', 'east', 'north'), manifest['coverage']))
    manifest['artifacts'] = [a for a in manifest['artifacts'] if a['id'] != 'includedRoutes']
    names = {'manifest.json'}
    files = []
    for artifact in manifest['artifacts']:
        filename = artifact['filename']
        if not filename or filename.startswith('.') or '/' in filename or '\\' in filename or filename.lower() in names or filename.lower() == 'routes.sqlite':
            raise ValueError(f'{pack}: unexpected artifact {filename!r}')
        names.add(filename.lower())
        file = pack / filename
        if not file.is_file() and not artifact['required']:
            continue
        if file.is_symlink() or file.stat().st_size != artifact['bytes'] or hashlib.sha256(file.read_bytes()).hexdigest() != artifact['sha256']:
            raise ValueError(f'{pack}: artifact mismatch: {filename}')
        files.append(file)
    if len(names) > 32 or sum(f.stat().st_size for f in files) >= 1_070_000_000:
        raise ValueError(f'{pack}: exceeds mobile archive budget')
    manifest['revision'] += '-review-base-01'
    region = manifest['regionID']
    filename = f'{region}-review-base.trailmappack'
    with zipfile.ZipFile(output / filename, 'x', compression=zipfile.ZIP_STORED, allowZip64=False) as archive:
        archive.writestr('manifest.json', json.dumps(manifest, indent=2, sort_keys=True) + '\n')
        for file in files:
            archive.write(file, file.name)
    return filename


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path, help='new output directory outside the app tree')
    output = parser.parse_args().output.resolve()
    if output.exists() or (ROOT / 'TrailMap') in output.parents or output == ROOT / 'TrailMap':
        parser.error('output must be new and outside the app tree')
    output.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=output.parent) as temp:
        staging = Path(temp) / 'packs'
        staging.mkdir()
        for directory in PACKS:
            stage_pack(ROOT / 'TrailMap' / directory, staging)
        staging.rename(output)
    for file in sorted(output.iterdir()):
        print(f'{file} ({file.stat().st_size} bytes)')


if __name__ == '__main__':
    main()
