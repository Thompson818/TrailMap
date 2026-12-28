# iPhone Create redesign — proposal for review

Status: design proposal, 26 December 2026. User decisions incorporated; design remains for review before implementation. Supersedes the R3 right-rail interaction in the development roadmap once approved.

## Goal and flow
1. Create opens an installed-map selection screen with search and clear coverage names. Selecting a map opens a new draft on that map. Empty library offers a route to install or import a map.
2. The editor dedicates the screen to the map. A safe-area top bar displays the editable route name and Close. A labeled Route points / Pins selector makes modes mutually exclusive. A concise hint explains double tap. Pan and pinch continue to navigate the map; double tap does not zoom.
3. In Route points, double tap places an ordered point. Tap selects a point and exposes a labeled Delete action; drag a marker to move it. Undo is clearly labeled and reverses the most recent edit, including point and pin moves or changes. Route geometry and distance/elevation update after changes, with loading or unavailable states.
4. In Pins, double tap creates a pin and opens its name and icon editor. Tap an existing pin to edit or delete; drag moves it. Dismissal behavior for a newly created pin needs a decision. Selected objects show an obvious selection ring, a generous hit target, and accessible alternatives for gestures.
5. Save sits immediately above the elevation profile. Save stores the route and pins locally with the map identifier, so Library can group and reopen it. Close returns to map selection; when edits are unsaved, ask for confirmation before discarding. Offer Save, Discard and Keep Editing. Save stays in the editor and shows Saved; when invoked from Close, return to map selection only after save succeeds.

## Layout and accessibility
See [mockup](iPhone-Create-Mockup.svg). System typography and SF Symbols with text labels, warm TrailMap orange, rounded materials and safe-area insets. Keep the map visible while editing. The elevation profile stays expanded at the bottom and controls must adapt to Dynamic Type, landscape and VoiceOver. Provide accessible Add point/Pin at map center and move via coordinates or accessibility actions because double tap and dragging alone are not accessible. Avoid overlapping targets and gesture conflicts; selection takes precedence over map panning at a marker.

## Model and engineering handoff
Use the existing route bundle, ordered segments, points, pins, stored profiles and stable map/pack ID. Keep imported segment names/colors and unknown fields intact when editing; do not flatten or discard data. Explicit editor state: map selection, draft, placement mode, selected object, pin editor, save state and discard confirmation. Serialize mutations through one editor model; undo snapshots or commands need to include geometry and pin edits if that option is chosen. Debounce routing/elevation after a drag ends, prevent stale asynchronous results overwriting newer edits, and preserve the old saved route until an atomic save succeeds. Treat missing map/terrain and direct-line fallback visibly. Save should associate the map without duplicating it. Keep a recoverable local draft through tab switches and app termination. Reopening a saved route from Library edits and updates that same route. The iPhone exposes one continuous route while preserving imported segments and their metadata. Route over available trails and roads, with a visible straight-line fallback.

## Verification before release
- Create → select Tahoe → double tap points → drag → select/delete → undo → save → Library → reopen, including relaunch and airplane mode.
- Double tap never zooms; pan/pinch work in both modes; exactly one mode is active; pin creation, edit, move and delete work without creating route points.
- Test close with clean, dirty and saved drafts, cancel/discard/save decisions, interrupted save and recovery; verify existing saved data is never silently lost.
- Verify route snapping and visible fallback, distance/elevation updates, slow or missing terrain, and stale request cancellation. Check multi-segment imports retain all data.
- Validate map linkage, missing-map warning, route persistence and editing after restart. Test VoiceOver, large Dynamic Type, small screens, landscape, touch targets and physical-device gesture handling.

## Decisions and remaining details
Use a searchable list of installed maps; edit pins in a compact bottom sheet with name, icon and Delete. After Save, stay in the editor and show Saved. Treat the saved state as clean until the next edit. Keep a recoverable draft across interruptions. For a newly created pin, propose that Cancel removes the unsaved pin and Save adds it; confirm this detail during design review. Preserve imported segment structure even though segment controls are hidden on iPhone.
