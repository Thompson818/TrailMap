# Route-search schema fixtures

These files are **test fixtures only**. They are not repository catalogs, do not describe publishable packs, and must not be copied into production catalog endpoints or app bundle catalog resources.

- `routes-index-v2.fixture.json` is an uncompressed, human-readable example of the proposed `trailmap-routes-index` schema version 2 described in `Plans/TrailMap-Repository-Route-Search.md`.
- SHA-256 values are intentionally zero-filled placeholders so accidental use as a real publication input is detectable. A producer test may validate shape but must not validate these as real artifact digests.
- Duplicate route names are deliberate: they exercise the rule that identity is `(repository, regionID, packRevision, routeID)`, never display name.
- The ultralight empty section is deliberate: presence with `routes: []` is an authoritative empty indexed section, while absence would mean unindexed/unknown.

A real publisher emits a deterministic gzip-compressed artifact and records the exact compressed byte count/digest in the repository catalog's root `routesIndex` descriptor. This directory deliberately contains no `catalog.json`.
