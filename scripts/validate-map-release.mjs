import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { dirname, resolve } from 'node:path';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const readJson = async (path) => JSON.parse(await readFile(resolve(root, path), 'utf8'));
const catalog = await readJson('data-pipeline/source-catalog.json');
const manifest = await readJson('data-pipeline/release-manifest.example.json');
const errors = [];
const requireFields = (value, fields, label) => fields.forEach((field) => {
  if (value[field] === undefined || value[field] === null || value[field] === '') errors.push(`${label} is missing ${field}`);
});

requireFields(catalog, ['catalogVersion', 'product', 'sources'], 'catalog');
requireFields(manifest, ['manifestVersion', 'releaseId', 'status', 'coverage', 'sources', 'layers', 'assets'], 'manifest');
const sourceIds = new Set();
for (const source of catalog.sources ?? []) {
  requireFields(source, ['id', 'name', 'role', 'sourceType', 'attribution', 'license', 'refresh'], 'catalog source');
  if (sourceIds.has(source.id)) errors.push(`duplicate source id: ${source.id}`);
  sourceIds.add(source.id);
}
for (const id of manifest.sources ?? []) if (!sourceIds.has(id)) errors.push(`manifest references unknown source: ${id}`);
const layerIds = new Set();
for (const layer of manifest.layers ?? []) {
  requireFields(layer, ['id', 'kind', 'sourceId', 'offlineReady'], 'manifest layer');
  if (layerIds.has(layer.id)) errors.push(`duplicate layer id: ${layer.id}`);
  layerIds.add(layer.id);
  if (!sourceIds.has(layer.sourceId)) errors.push(`layer ${layer.id} references unknown source: ${layer.sourceId}`);
}
for (const asset of manifest.assets ?? []) {
  requireFields(asset, ['url', 'bytes', 'sha256', 'sourceId'], 'manifest asset');
  if (!sourceIds.has(asset.sourceId)) errors.push(`asset references unknown source: ${asset.sourceId}`);
  if (asset.sha256 && !/^[a-f0-9]{64}$/i.test(asset.sha256)) errors.push(`asset has invalid SHA-256: ${asset.url}`);
}
if (errors.length) {
  console.error(`TrailMap release validation failed:\n- ${errors.join('\n- ')}`);
  process.exitCode = 1;
} else {
  console.log(`TrailMap release contract valid: ${manifest.releaseId} (${sourceIds.size} sources, ${layerIds.size} layers, ${manifest.assets.length} packaged assets)`);
  if (manifest.status === 'prototype') console.log('Manifest is a prototype contract; no statewide assets are published yet.');
}
