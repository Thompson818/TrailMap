# TrailMap Library and Navigate Route-Management Design Specification

Scope: design only. No code changes or PR are included. This specification is based on the current SwiftUI implementation in `Thompson818/TrailMap`, Apple Human Interface Guidelines, and Apple's current Maps hiking-route behavior.

## 1. Product decisions

1. Offline maps remain the top-level Library objects. Routes never become a top-level tab, segment, or peer of maps.
2. Routes are hidden by default. Each map exposes routes through an explicit disclosure control.
3. Expanded map content always separates:
   - `Custom Routes`: user-owned, editable, shareable, deletable.
   - `Included Routes`: package-owned, read-only, potentially hundreds of rows.
4. Included routes are never individually edited or deleted. Removing the owning map package removes them from Library. Sharing/exporting included routes is hidden in v1 unless package licensing explicitly permits it.
5. Custom routes survive package removal. While their associated package/map is missing, they remain visible in a collapsed `Unassigned Routes` section below the map list and become available again after reinstall/relink validation.
6. Navigate uses a compact route selector. With no selection there is no grabber, empty pull-up panel, or empty elevation/details state.
7. Route selection is explicit, searchable, and filterable. Selecting a route shows a compact summary first; full details require an explicit expansion control.
8. Clearing a route collapses back to the compact selector and never automatically opens another picker, menu, or sheet.
9. Filters use only real metadata currently confirmed for the data model: route name, distance, and elevation gain. Do not expose inferred difficulty, area, rating, or popularity. Apple Maps also uses route type, but TrailMap should not add it as a filter until its production metadata contract is confirmed.

## 2. Current implementation anchors

Modify or replace behavior in these existing places:

- `TrailMap/TrailMapApp.swift`
  - `NavigationRoutePickerSheet` — currently a searchable large sheet, but only name search and no filters or clear-selection row.
  - `LibraryScreen` — currently renders `mapRow` followed immediately by `routeRows(for:)`, so routes are visible by default.
  - `LibraryScreen.routeRow` — currently offers share/details/delete without ownership distinction.
  - `LibraryScreen.otherRoutes` — current catch-all for unlinked/missing-map custom routes; replace with the specified collapsed `Unassigned Routes` section.
  - `ActiveMap.navigationRoutePicker` — currently always appears inside the bottom route block.
  - `ActiveMap.navigateRouteBlock` — currently always renders a pull-up surface and grabber even when no route is selected.
  - `ActiveMap.navigationElevationContent` — currently exposes the empty copy `Select a route to see elevation details.`; remove that user-visible empty details state.
- `TrailMap/Library.swift`
  - `MapLibrary.routes` currently represents user/custom route files and should remain custom-only.
  - `routeMapLinks`, `linkedMap(for:)`, `hasMissingLinkedMap(for:)`, and `activeRouteID` are the existing association and selection mechanisms to extend.
  - `routesOverlapping(_:)` is the current overlap source used by Navigate.
- `TrailMap/RouteModels.swift`
  - `TrailRoute.summaryDistanceMeters` and `summaryGainMeters` already provide two required filter/display fields.
- `TrailMap/OfflinePacks.swift`
  - `OfflinePackStore.remove(_:)` currently deletes package files without route-specific cascade messaging; removal confirmation must explain route consequences.
- `data-pipeline/route_catalog/build_tahoe_routes.py`
  - Prototype catalog schema confirms `name`, `distance_m`, `gain_m`, `loss_m`, geometry/profile, and recipe/warning payloads. Do not treat generated difficulty or area as existing metadata; neither exists.

## 3. Data and state model

### 3.1 Route identity and ownership

Introduce a lightweight presentation/index model rather than merging included package rows into mutable user route storage:

```swift
enum RouteOwnership: Equatable {
    case custom
    case included(packageID: String, packageRevision: String)
}

enum RouteNamespace: String, Codable {
    case custom
    case included
}

struct LibraryRouteID: Hashable, Codable {
    var namespace: RouteNamespace
    var packageID: String?      // required for included routes; nil for custom
    var routeID: String

    var storageKey: String {
        switch namespace {
        case .custom:
            return "custom:\(routeID)"
        case .included:
            return "included:\(packageID ?? "unknown"):\(routeID)"
        }
    }
}

enum RouteAvailability: Equatable {
    case available
    case partiallyCovered
    case mapMissing(packageIDOrMapKey: String)
    case unassigned
    case invalidCatalogEntry
    case invalidGeometry
}

struct LibraryRouteItem: Identifiable {
    var id: LibraryRouteID
    var name: String
    var distanceMeters: Double?
    var gainMeters: Double?
    var lossMeters: Double?
    var ownership: RouteOwnership
    var availability: RouteAvailability
    var linkedMapKey: String?
    var route: TrailRoute?        // custom routes are already decoded; included routes decode lazily

    var isReadOnly: Bool {
        if case .included = ownership { return true }
        return false
    }
}
```

Important behavior:

- `MapLibrary.routes` continues to mean custom/user routes only. Do not write included routes to the custom route directory.
- Add a separate included-route catalog index, for example `RouteCatalogStore`, keyed by stable `regionID`/package ID and package revision.
- Included route list rows should be loaded from lightweight catalog metadata. Decode geometry/profile lazily only for details, rendering, or selection.
- Namespace active route persistence. Existing bare `activeRouteID` values migrate once as `custom:<routeID>`. This prevents collisions between a custom route and an included route with the same source ID.

### 3.2 Stable custom-route association

Use a stable association key, not only a transient `MapRecord.id` UUID:

```swift
enum MapAssociationKey: Hashable, Codable {
    case regionPackage(regionID: String)
    case importedMap(mapID: UUID)
}
```

Association resolution order for a custom route:

1. Explicit association exists and the target is installed: place under that map; availability is `available` or `partiallyCovered` depending on coverage.
2. Explicit association exists but the target is missing: place in `Unassigned Routes`; availability is `mapMissing`. Preserve the association.
3. No explicit association and exactly one installed map fully covers the route: treat as an inferred association and place under that map. When the user successfully opens it in Navigate, persist the explicit association.
4. No explicit association and zero or multiple installed maps fully cover the route: place in `Unassigned Routes`; availability is `unassigned`.

Do not delete `routeMapLinks` when a package/map is removed. They are required for relinking.

### 3.3 Library UI state

```swift
struct LibraryRouteUIState: Equatable {
    var expandedMapIDs: Set<UUID> = []
    var unassignedRoutesExpanded = false
    var presentedIncludedBrowserMapID: UUID? = nil
    var selectedRouteDetails: LibraryRouteID? = nil
    var deletingCustomRouteID: LibraryRouteID? = nil
}
```

Rules:

- `expandedMapIDs` starts empty on launch; do not persist expansion as a user preference.
- `unassignedRoutesExpanded` starts false.
- Collapsing a map never deletes route state.
- If a package disappears while its included-route browser is open, dismiss/pop that browser and show a non-destructive library message.

### 3.4 Navigate UI state

Replace the current Boolean block expansion model with this exact state machine:

```swift
enum NavigationRouteControlState: Equatable {
    case selector   // no active route; compact Select Route control only
    case summary    // active route; compact summary visible, details hidden
    case details    // active route; full details visible
}

struct NavigateRouteUIState: Equatable {
    var detailsExpanded = false
    var pickerPresented = false

    func controlState(activeRoute: LibraryRouteItem?) -> NavigationRouteControlState {
        guard activeRoute != nil else { return .selector }
        return detailsExpanded ? .details : .summary
    }
}
```

Transition rules:

| Event | Transition |
|---|---|
| Tap `Select Route` | `pickerPresented = true`; no details state shown |
| Choose route in picker | set namespaced active route ID; `detailsExpanded = false`; `pickerPresented = false`; frame route once |
| Tap `Details` / expansion chevron in summary | `detailsExpanded.toggle()` |
| Tap clear (`xmark`) in summary/details | clear active route ID; `detailsExpanded = false`; do not change `pickerPresented`; never open another menu |
| Choose `Clear Route` in picker | clear active route ID; `detailsExpanded = false`; dismiss picker; never chain another presentation |
| Active included route's package is removed | clear active route ID if it belongs to that package; collapse to `.selector` |
| Active custom route becomes unavailable | clear active route ID for rendering/navigation; preserve the custom route and its association in Library |
| App relaunch | restore active route only if it still exists, its package/map is installed, and it overlaps the active map |

## 4. Library design

### 4.1 Component hierarchy

```text
LibraryScreen
└── NavigationStack
    └── Library content
        ├── Library header/actions
        ├── OfflineMapList
        │   └── ForEach installed/top-level maps
        │       └── MapDisclosureCard
        │           ├── MapSummaryRow
        │           │   ├── primary Open-in-Navigate button area
        │           │   ├── RoutesDisclosureButton (chevron)
        │           │   └── MapActionsMenu (ellipsis)
        │           └── expanded route content
        │               ├── CustomRoutesSection
        │               │   ├── section header + count
        │               │   ├── CustomRouteRow ...
        │               │   └── empty/loading/error state
        │               └── IncludedRoutesSection
        │                   ├── section header + count
        │                   ├── IncludedRoutesBrowserRow
        │                   └── unavailable/empty state
        └── UnassignedRoutesSection
            ├── collapsed header + count
            └── expanded CustomRouteRow ...
```

Use real SwiftUI list-row semantics and accessibility even if the visual card styling remains consistent with the current dark TrailMap palette. Do not nest large interactive areas inside one another in a way that makes VoiceOver order ambiguous.

### 4.2 Map rows

Each top-level row represents one offline map/package.

Contents:

- Map icon or location icon.
- Map name.
- Status line: `Ready`, `Covers your location`, or package issue.
- Optional route count line when expanded/collapsed: `3 custom · 248 included` if counts are known.
- Trailing controls:
  1. A dedicated 44×44 pt disclosure button with `chevron.down`/`chevron.right`, accessibility label `Show routes for [map name]` / `Hide routes for [map name]`.
  2. Existing ellipsis menu for map actions.

The primary map-name area continues to open the map in Navigate. The chevron is the only control that toggles route visibility. This avoids accidental expansion when the user intends to navigate.

### 4.3 Expanded map route content

When expanded, show two visually separate labeled groups in this order:

#### `Custom Routes`

- Header: `Custom Routes` plus count.
- Row content: route name; distance and elevation gain when available; then secondary segment/pin or coverage/status metadata.
- Normal row actions:
  - `Open in Navigate`
  - `Edit Route`
  - `Share Route`
  - `Route Details`
  - `Delete Route` destructive, with confirmation
- If map/package missing or not fully usable:
  - `Open in Navigate` and `Edit Route` are disabled or omitted with explanatory status text.
  - `Route Details`, `Share Route`, and `Delete Route` may remain because the user-owned data still exists.
- Empty state inside the group: `No custom routes` plus optional `Create Route` action for that map.

#### `Included Routes`

- Header: `Included Routes` plus count.
- Do not render hundreds of package rows inline.
- Show one row: `Browse Included Routes`, secondary text such as `248 routes in this package`, trailing `chevron.right`.
- Tapping pushes a dedicated browser in the existing `NavigationStack` rather than opening a chained modal.
- Empty package state: `No included routes in this package`.
- Missing/corrupt catalog state: `Included routes are unavailable` with a retry/reinstall hint. Never offer per-route deletion.

### 4.4 `Unassigned Routes`

Placement and behavior are explicit requirements:

- Appears once, below the complete offline-map list.
- Title exactly: `Unassigned Routes`.
- Collapsed by default.
- Header shows count and a chevron.
- Not a tab, segmented control, filter, or peer of offline maps.
- Contains only custom routes that either have no associated map or whose associated map/package is not installed.
- Included routes never appear here because they are removed with their owning package.

Expanded rows show:

- Route name.
- Distance/gain when available.
- Status:
  - `No associated map`
  - `Map package not installed`
  - `Reinstall [package/map name] to use this route` when the missing package identity is known.

Allowed actions: details/share/delete. Edit/open are unavailable until association resolves. After reinstall, validate coverage before relinking. If validation succeeds, the row moves back under the reinstalled map automatically. If coverage no longer matches, keep it in `Unassigned Routes` and show `Installed map does not cover this route`.

### 4.5 Package removal confirmation

Any UI that removes a package/map must use copy like:

> Remove “[Package Name]”?  
> This removes the offline map and its [N] included routes. Your custom routes are kept and will appear in Unassigned Routes until the package is reinstalled.

Buttons: `Remove` destructive, `Cancel`.

After removal:

- Included routes disappear immediately.
- Custom routes survive and move to `Unassigned Routes` when their target is missing.
- If the active Navigate route came from the removed package, clear it.
- Do not delete custom route files or associations.

## 5. Included Routes browser

### 5.1 Component hierarchy

```text
IncludedRoutesBrowser(mapID/packageID)
└── NavigationStack destination
    ├── RouteFilterBar
    │   ├── LengthFilterChip
    │   └── ElevationGainFilterChip
    ├── List
    │   └── IncludedRouteRow ...
    └── navigationDestination
        └── IncludedRouteDetails
```

### 5.2 Browser behavior

- Title: `Included Routes`.
- Use `.searchable(text:placement:prompt:)` with prompt `Search included routes`; keep search visible while browsing.
- Use a horizontal filter row below search, following Apple's Maps pattern of compact filter chips.
- Only two filter dimensions in v1:
  - `Length`
  - `Elevation Gain`
- Do not include difficulty, area, rating, crowd level, or inferred location filters.
- Use a plain lazy `List`; do not decode or render route geometry for list rows.

Recommended fixed internal filter bands, stored in meters and displayed in the user's units:

| Filter | Options |
|---|---|
| Length | Any, under 5 km, 5–10 km, 10–20 km, 20 km or more |
| Elevation gain | Any, under 300 m, 300–600 m, 600–1,000 m, 1,000 m or more |

Exact filter state:

```swift
struct IncludedRouteFilter: Equatable {
    enum Band: Equatable {
        case any
        case range(minMeters: Double?, maxMeters: Double?)
    }

    var searchText = ""
    var length: Band = .any
    var elevationGain: Band = .any
}
```

Matching rules:

- Search text is trimmed and matched case/diacritic-insensitively against route name.
- Search, length, and gain are combined with AND.
- Missing distance/gain metadata is included when that filter is `Any` and excluded when that filter is active.
- Default ordering is localized name ascending. With a nonempty query, rank exact matches first, then prefix matches, then substring matches; use localized name ordering within each rank.
- Include `Clear Filters` only when a filter is active.

### 5.3 Rows and details

Included browser row:

- Name, maximum two lines.
- Secondary line: localized distance and elevation gain, omitting missing values.
- Small read-only/package cue such as a package icon or the caption `Included`; avoid clutter.
- No delete swipe action, no edit action, no destructive menu.

Tap behavior:

- Tap pushes `IncludedRouteDetails`; it does not immediately switch to Navigate.
- Details show name, distance/gain/loss, elevation profile when available, route geometry status, warnings/attribution/provenance, and package name/revision.
- Prominent action: `Open in Navigate`.
- `Open in Navigate` is disabled with explanatory text when geometry is invalid, the package was removed, or the installed map does not fully cover the route.
- No `Edit` or `Delete` actions. Hide `Share` in v1 unless explicit package licensing permits export.

Empty states:

- No package catalog: `No included routes` / `This package does not include a route catalog.`
- No matches: `No Results` / `Try changing search or filters.` plus `Clear Filters`.
- Catalog error: `Included routes unavailable` / `Reinstall the package or try again later.`

## 6. Navigate design

### 6.1 Component hierarchy

```text
ActiveMap
└── map canvas and existing map controls
    └── NavigationRouteControl
        ├── selector state
        │   └── SelectRouteButton
        ├── summary state
        │   └── RouteSummaryCard
        │       ├── route name + compact metrics
        │       ├── ChangeRouteButton / main route-picker target
        │       ├── DetailsToggleButton
        │       └── ClearRouteButton
        ├── details state
        │   └── RouteDetailsPanel
        │       ├── elevation profile or unavailable state
        │       ├── distance/gain/loss metadata
        │       ├── coverage/package/read-only status
        │       └── Frame Route action
        └── sheet: NavigationRoutePickerSheet
            ├── search field
            ├── Length/Elevation filter chips
            ├── Clear Route row when a route is active
            └── route rows limited to the active/overlapping map
```

### 6.2 Collapsed selector state

When no route is selected:

- Show one compact floating bottom control: route icon + `Select Route` + chevron.
- Minimum height 44 pt; visual target approximately 52 pt.
- Use the existing glass/pill visual language, but remove the large empty bottom card.
- No drag grabber.
- No elevation placeholder.
- No pull-up surface.
- Tapping opens the picker sheet. This is the only way the picker appears; it is never opened automatically after clearing or invalidation.

### 6.3 Picker sheet

Update the existing `NavigationRoutePickerSheet` rather than creating a separate competing picker:

- `NavigationStack` + `List` + `.searchable`, title `Select Route`.
- Presentation: `.presentationDetents([.medium, .large])` with visible drag indicator. Use medium initially when the list is short; large remains available for long lists.
- `Cancel` in the cancellation toolbar.
- Routes are limited to routes overlapping the currently active map, matching current behavior.
- Keep it simple: one searchable/filterable list, not the full Library browser.
- Rows show name, distance/gain, and ownership caption `Custom` or `Included`; partial routes also show `Partially covered`.
- Reuse the same length/elevation-gain filter model as the Included Routes browser.
- When a route is active, include a top `Clear Route` row with `xmark`. It is not destructive and requires no confirmation because no data is deleted.
- Selecting a row sets the namespaced active route ID, dismisses the sheet, resets scrub state, and frames the route once.
- Selecting the already active row still dismisses the sheet and does not expand details.
- Do not chain the details panel, another menu, or another sheet after dismissal.

### 6.4 Compact selected summary

After selection, replace the selector with a compact summary card:

- Route name, maximum one line in compact width/two lines with larger Dynamic Type.
- Compact metrics: distance and elevation gain when present, for example `5.2 mi · 900 ft`.
- Ownership/read-only cue only when useful: `Included` for package routes.
- Explicit `Details` control or chevron with 44×44 pt hit target.
- Explicit close control (`xmark`) with accessibility label `Clear selected route`.
- Main route-title/metrics area may reopen the picker to change route; keep it visually distinct from the Details and Clear hit areas.

Default collapsed summary should remain below roughly 96 pt in standard type, excluding safe-area inset. Dynamic Type may grow naturally.

### 6.5 Expanded details

Details appear only after explicit user expansion and only when a route is selected.

Contents in order:

1. Elevation profile when available.
2. Distance, elevation gain/loss, and coverage status.
3. Package/read-only attribution for included routes.
4. Existing relevant route warnings/errors.
5. `Frame Route` action.

Elevation-unavailable state inside an actually selected route may say `Elevation profile unavailable`; never show the former empty state `Select a route to see elevation details.`

Expansion/collapse:

- Use opacity/height animation consistent with existing UI.
- Honor Reduce Motion by replacing movement with crossfade.
- Collapse control uses labels `Expand route details` / `Collapse route details` and exposes expanded state to assistive technologies.

### 6.6 Clearing selection

Clear behavior must be exact:

- `xmark` in summary/details clears selection immediately.
- No confirmation because no route data is deleted.
- The card collapses directly to the `Select Route` selector.
- The picker does not open automatically.
- No menu opens automatically.
- Any elevation scrub state is reset.
- Persisted active route storage is cleared.

## 7. Accessibility requirements

- Every control has a minimum 44×44 pt hit target.
- Disclosure controls use labels including the map name and expose expanded/collapsed state.
- Route rows expose name, distance/gain, ownership, availability, and selected state in a logical order.
- Included rows are announced as read-only package content where actions are available.
- Destructive actions appear only for custom routes or whole-package removal, never individual included routes.
- Filter chips expose selected values, for example `Length filter, 5 to 10 kilometers`.
- Search fields have meaningful labels and remain visible while results are shown.
- Use `ContentUnavailableView` for empty/error states where practical.
- Do not rely on orange/color alone to communicate unavailable or partially covered states; include text or symbols.
- Support Dynamic Type: metrics may wrap, row heights may grow, and horizontal filter chips may scroll.
- Honor Reduce Motion and safe-area constraints.
- VoiceOver order for a map row should be: map name/status/open action, route disclosure, map actions. Expanded content follows the map row before the next map.

## 8. Edge cases and implementation rules

1. Hundreds of included routes: browser list must use lightweight indexed metadata and lazy rendering; decode geometry/profile only when needed.
2. Duplicate route IDs across custom/included or across packages: namespaced `LibraryRouteID` prevents collisions.
3. Missing distance or gain: omit the value in display; exclude the row when that metadata dimension is actively filtered.
4. Multiple installed maps cover an unlinked custom route: keep it unassigned until user action creates an explicit association; do not silently guess.
5. Exactly one installed map covers an unlinked custom route: infer placement for display, then persist association after successful open/use.
6. Package revision changes: relink by stable package/region ID only after validating that the installed map still covers the custom route. If validation fails, keep it unassigned with explanatory copy.
7. Package removal while browsing: dismiss the affected browser/details view and clear any active included route from that package.
8. Partial route coverage in Navigate: preserve current overlap behavior, but label rows `Partially covered`; Library `Open in Navigate` should continue to require full coverage unless product behavior is intentionally changed.
9. Corrupt included catalog entry: exclude it from count/list if it cannot be decoded at all; show a package-level error if catalog loading fails.
10. Corrupt custom route: keep the file, show an error row/details message, and allow delete/share recovery behavior already supported by the custom-route store.
11. Active route invalidated by deletion/package removal: clear selection and collapse to selector; never auto-open the picker.
12. Offline behavior: included-route browsing must work entirely from installed package data; do not require network.
13. Measurement units: filter labels and route metrics use the app's existing metric/imperial setting, while filtering remains meter-based internally.

## 9. Recommended implementation file map

Minimum-change path:

- `TrailMap/Library.swift`
  - Keep custom-route persistence.
  - Add namespaced active-route migration and stable association-key handling.
  - Expose custom/included item queries and unassigned-route queries.
- New `TrailMap/RouteCatalog.swift`
  - Package catalog loading, lightweight included-route index, ownership metadata, lazy geometry decode.
- `TrailMap/OfflinePacks.swift`
  - Package removal cascade messaging and invalidation notifications.
- `TrailMap/TrailMapApp.swift`
  - Update `LibraryScreen` expansion/grouping/unassigned behavior.
  - Update `NavigationRoutePickerSheet` search/filter/clear behavior.
  - Replace `navigateRouteBlock` behavior with `NavigationRouteControl` state machine.
- Optional but recommended extraction because `TrailMapApp.swift` is already very large:
  - `TrailMap/LibraryRouteUI.swift` for Library rows/browser.
  - `TrailMap/NavigateRouteControl.swift` for selector/summary/details/picker presentation.

## 10. Acceptance checklist

Library:

- [ ] Offline maps remain top-level rows.
- [ ] Routes are hidden by default on launch.
- [ ] Each expanded map shows separate `Custom Routes` and `Included Routes` groups.
- [ ] Included routes open a dedicated searchable/filterable browser rather than rendering hundreds inline.
- [ ] Only name, distance, and elevation gain are searchable/filterable in v1.
- [ ] Included routes expose no edit/delete/share actions in v1.
- [ ] Removing a package removes included routes and preserves custom routes.
- [ ] Missing/unassociated custom routes appear in collapsed `Unassigned Routes` below the map list.
- [ ] Reinstalling a package relinks eligible custom routes after validation.

Navigate:

- [ ] No selection shows only a compact `Select Route` control.
- [ ] No empty pull-up panel, grabber, or elevation placeholder appears.
- [ ] Picker is a simple searchable/filterable list.
- [ ] Selecting a route shows compact summary first, not full details.
- [ ] Details require explicit expansion.
- [ ] Clearing selection collapses directly to selector and never opens another menu/sheet automatically.

## 11. Apple references used

- Apple Human Interface Guidelines: sheets, search fields, disclosure controls, lists and tables, layout, accessibility, buttons, menus, and pickers.
- Apple Support, iPhone: `Save walks or hikes in Maps` — confirms national-park hike browsing, length/elevation/route-type filters, saved custom routes, and offline route access.
- Apple Support, Mac: `Save walks or hikes in Maps` — confirms place-card hike browsing, `More` list behavior, `Add to Routes`, and Routes library organization.
- Apple Newsroom, September 2024: confirms Apple Maps hike discovery, length/elevation/route-type filtering, offline hikes, custom walking routes, and compact hike cards with distance/elevation-summary patterns.
