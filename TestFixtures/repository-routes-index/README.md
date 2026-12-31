# Repository routes-index fixtures

These are small synthetic schema-v2 producer/validator fixtures only. They are
not production catalog data and do not approve or publish any route content.

- `catalog.json` is a candidate online-pack catalog containing two route-capable
  packs plus one intentionally unindexed ultralight pack.
- `pack-metadata.json` maps the two route-capable catalog regions to their
  schema-v2 `routes.sqlite` fixture files.
- The SQLite files contain only synthetic public fixture rows and minimal
  detail payloads so the producer can prove it reads package metadata rather
  than hand-authored route JSON.
