# TrailMap Route Explorer photos

**Status: architecture proposal only.** This plan adds no runtime feature, provider integration, or photo data. It does not assert that any route has approved photos or that any provider is ready for release.

## Product decision

Keep the existing compact Route Explorer preview as the default. Add a text-labeled **Photos** disclosure (accessibility label: “Photos for [route name]”) only when the currently previewed eligible route has locally available, validated photo references. Do not show thumbnails, a disabled button, or a loading placeholder in the compact preview. Changing the highlighted route in the overlap picker updates eligibility locally; it does not fetch photos.

Tapping **Photos** presents a taller, scrollable native sheet for the exact previewed route. Use a route-name heading, an explicit close control, and a caption, visible photographer/required license credit, and descriptive **View photo source** link for each image. Open source links only on a separate user tap. Closing the sheet returns to the same preview and overlap selection if still valid; opening Photos never selects or activates a route. Dismiss if the underlying route or pack context ceases to match.

The UI attachment point is `RouteExplorerPreviewPanel` in [`TrailMapApp.swift`](../TrailMap/TrailMapApp.swift), not the map renderers or the route-activation flow. Preserve the interaction behavior in the [Route Explorer architecture](TrailMap-Route-Explorer-Architecture.md).

## Identity and optional metadata

- Key the metadata by the exact tuple `(repository, regionID, packRevision, routeID)`, where `repository` is the stable repository identifier. The identifiers in `RepositoryRouteSearchRouteReference` in [`RepositoryRouteSearch.swift`](../TrailMap/RepositoryRouteSearch.swift) are an existing precedent. Resolve from authoritative pack context, not `RouteExplorerCandidate.id` alone, display names, geometry, proximity, or cross-repository mirror grouping. Missing or ambiguous provenance means no disclosure.
- Allow only eligible public included routes. Custom, imported-as-custom, or otherwise private routes are ineligible even if a bare ID, title, or track matches a public route. A revision change does not inherit references; carry-forward requires explicit editorial verification and publication for the new key.
- Publish a versioned optional companion index through the trusted repository metadata path, separate from the route package and its schema. The disclosure consults an already-available local index snapshot; do not fetch metadata to decide whether to show it during browsing or preview. Missing, invalid, expired (where applicable), or unsupported metadata fails closed for Photos only. Older clients, older packs, route downloads, the offline map, and route selection remain independent of the index; no images are bundled into the route package.
- Each ordered reference records a stable photo ID, approved provider and explicit rendition locator, canonical source URL, caption, accessibility description, creator and required credit, license identifier/link or documented permission, cache permission/expiry, and editorial provenance. The publishing process records the reviewer, review date, and evidence linking the exact image to the exact route. No search query, keyword-based image lookup, generic image scraping, or automatic photo substitution is part of the design.

## Request, rendering, and caching boundaries

- The expanded sheet owns photo loading. No photo-provider request on app launch, map pan/zoom, browsing, overlap selection, or route preview. After explicit expansion (or an in-sheet retry), a dedicated client requests only the approved rendition, without transmitting map position, GPS, route queries, route names or IDs, private route data, or the internal metadata tuple. Do not attach app credentials, cookies, tracking parameters, or a referring route URL. The image provider still sees ordinary request metadata such as IP address and the requested public asset.
- Accept only HTTPS URLs matching a shipped provider allowlist of approved hosts and rendition endpoints; validate every redirect against it or reject redirects. Do not accept an arbitrary URL or endpoint from a metadata entry. Validate HTTPS source links against the approved provider source policy and open them externally only on user action, with no automatic link preview or web view load.
- Define hard, tested limits before implementation ships: references per route, concurrent transfers, transfer bytes per image, decoded pixel dimensions/memory, and request deadline. Stream with a byte cap even when length is absent or false; validate actual image format and dimensions before decoding. Cancel pending loads on dismissal, preview/pack identity changes, or view teardown; ignore stale callbacks so a response cannot populate another sheet.
- Cache only if both the license and provider terms permit it. Use an evictable bounded cache keyed by exact route tuple plus photo/rendition version, enforce the stricter expiry and storage policy, and invalidate on revocation or replacement when updated metadata is available. If caching is not permitted, disable persistent and automatic HTTP disk caching for those requests. Display eligible cached images offline only while their metadata and cache permissions remain valid; do not bypass restrictions as an offline fallback.

## Sheet states

| State | Behavior |
| --- | --- |
| Loading | Show a stable native progress state, keep Close available, and avoid decorative shimmer. |
| Available | Render approved images in editorial order with their caption, credit/license, and source link. Allow partial success without hiding valid photos or claiming missing ones are available. |
| Empty | If references are withdrawn or none remain valid after opening, show “No photos available for this route.” Remove the disclosure on return if there is no valid local reference. |
| Offline | Show permitted, unexpired cached photos if available; otherwise explain that photos need a connection. Offer a manual retry when a connection is available. |
| Error | Explain that photos could not load and offer a manual retry for transient failures while the sheet is open. Reject invalid, oversized, or policy-blocked assets without retry loops. Route preview stays usable. |

## Verification and release gates

- **Identity and network:** Use fixtures and an intercepted transport to verify exact tuple matching (including same ID across repositories or revisions), custom/private exclusion, and package compatibility with no metadata. Assert zero provider traffic before expansion and after dismissal, no requests from map interactions, exact allowlisted request shape, rejection of unsafe redirects and oversized/invalid responses, and cancellation/late-response isolation.
- **Accessibility and offline:** Test VoiceOver order, a descriptive disclosure and source links, supplied image descriptions, status announcements, sheet focus on open and return focus on dismissal. Verify Dynamic Type and compact-height scrolling, reachable controls (including Close), and Reduce Motion without custom animated transitions or shimmer. Test cold and warm offline behavior, cache expiry, reconnect/retry, partial success, empty and error states, and preservation of the original route selection.
- **Provider and rights approval:** Before enabling a provider, document permission for the actual in-app fetching/display model and planned caching, rendition and rate limits, required attribution and source links, privacy expectations, and takedown/revocation handling. Publish only licensed or explicitly permitted images; unknown or incompatible terms block release of those references.
- **Editorial relevance:** Require human approval for each exact route-revision/photo pairing, caption accuracy, and attribution completeness. Prefer a verifiable part of the named route (trailhead, segment, or viewpoint) over a generic regional image. A location tag, matching name, or nearby trail alone is not evidence of relevance. Do not publish references that fail review. Keep Photos absent until approved metadata is available.
