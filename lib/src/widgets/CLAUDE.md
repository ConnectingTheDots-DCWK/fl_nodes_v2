# Widgets: gestures

How pointers, trackpads and touches reach the canvas in `lib/src/widgets/`. Root: `../../CLAUDE.md`.

See also:
- `lib/CLAUDE.md` (mandatory): the slot and rebuild rules `node_editor.dart` is built on
- `lib/src/menus/CLAUDE.md` (optional): the context menus a press opens

## Gestures

`_CanvasGesture` is `{ none, pan, marquee, port, blocked }`. **`blocked` needs
to exist**: neutral falls through to the pan branch, so a press that must not
become a drag cannot simply stay `none`.

Neither the canvas `ScaleGestureRecognizer` nor `NodeView`'s pan recogniser
filters by button — `GestureDetector` has no `allowedButtonsFilter`. Both are
gated on `_pointerButtons & kSecondaryButton` instead, following the existing
`kMiddleMouseButton` test. Before that, a right-press over a handle started a
real wire.

**A trackpad is two different devices depending on where the app runs.**
Native desktop sends `PointerPanZoom*`, which `_handlePanZoom*` reads — and
**only** they: `ScaleGestureRecognizer` accepts pan-zoom whatever
`supportedDevices` says (it overrides `isPointerPanZoomAllowed` to `true`), so
the canvas recogniser heard every swipe as well. That panned twice, and since
`_handleScaleStart` reads `_pointerDownPosition` — the last *mouse* press — a
swipe after a click on a handle dragged a wire out of it. `_handleScaleStart`
blocks a `details.kind == trackpad` gesture. The zoom is pinned at
`localPosition + localPan`: `localPosition` on an update is where the gesture
began, not where the fingers are.

**Every drag recogniser over the canvas leaves the trackpad out**:
`supportedDevices: canvasDragDevices` on the node, the group handle, the
minimap bar and its grip. Unlike the scale recogniser, a drag recogniser
*does* honour that set for pan-zoom, and without it a swipe begun over one of
them was a drag of it. A swipe moves the drag's pointer and the camera
together, so the card only got selected and a wire from a handle stuck to the
scene a few pixels off, but a Windows pinch's `pan` carries the zoom's shift
and threw the card. **Windows hit-tests a pan-zoom at the cursor, not the
fingers**, so it is where the cursor rests that decides what a gesture lands
on, and a test has to put it there. A press on the pad still arrives as
`kind: mouse`, so a click and a click-drag reach all four. A new drag surface
on the canvas takes the same set.

**Windows sends the same event meaning something else**, and
`_applyDirectManipulation` is the branch for it — read in the engine,
shell/platform/windows/direct_manipulation.cc and `flutter_windows_view.cc`.
`pan` is not a finger translation: it is the `t` of DirectManipulation's content
transform `x ↦ s·x + t`, in window coordinates, whose scale is taken about the
fingers' centroid — so `t` already holds the `centroid × (1 − s)` a zoom about
them makes. And `position` is the mouse cursor's, not the fingers'. The
macOS reading, applied there, zoomed about the cursor *and* added that shift:
the view jumped by hundreds of pixels per pinch. The branch applies the
affine as it is to the viewport the gesture began on, shifted by
`origin × (s − 1)` because the editor's local frame is not the window's; at a
zoom limit it stops about the affine's fixed point, `shift / (1 − s)`. The
centroid itself is never known and never needed. One thing the engine does
that this cannot correct: it resets the content transform only after
**inertia**, so if a pinch ever ends without passing through it, the next
gesture's `pan` carries a stale term of `(1 − s) × T₀`. Unseen so far;
`LOG_POINTERS=true` on the example prints every raw event if it is. A
browser has no such event, so on the web a trackpad is wheel events, and the
engine (`pointer_binding.dart`, `_convertWheelEventToPointerData`) sorts them:
a wheel with `ctrlKey` — which is what a pinch *is* — becomes a
`PointerScaleEvent` with `scale = exp(-deltaY / 200)`, and the rest are
`PointerScrollEvent`s. **On the web every scroll pans** (`kIsWeb`, overridable
in tests through `debugWheelPansOverride`), command or control held zooms, and
a scale zooms. **Do not go back to the engine's `kind == trackpad`**: it is a
heuristic over non-standard `wheelDelta` fields, and the first cut of this fix
trusted it — a swipe on the author's laptop still read as a mouse and zoomed.
Firefox defeats it by design. Legacy fl_nodes reached the same blanket rule
for the same complaint; the price is that a mouse wheel pans in a browser,
which is what Figma and Miro do too. Do not scale the pinch by
`zoomSensitivity` — the engine's factor is what `InteractiveViewer` uses, and
the browser's own zoom feels the same.

**A two-finger touch is the root `Listener`'s**, for the trackpad's reason
from the other side. The canvas `ScaleGestureRecognizer` only hears fingers on
empty canvas — a card above it in the stack takes its own — so two fingers on
a card were two drags of it, and a pinch there threw and selected it. The
`Listener` hears every finger: `_handleTouch*` keep `_touches`, the second
finger calls `_abandonTouchGesture` — a node, waypoint or resize drag is
**cancelled**, through `history.cancelTransaction`, not committed, and a
wire is dropped — and `_touchNavigating` then refuses every start and tap
until the last finger lifts. The pinch is absolute from its baseline: scale is
the ratio of the fingers' spread, and the scene point under their starting
midpoint stays under the current one. That is also why a canvas pinch now
tracks the fingers exactly — the recogniser measured from where it won the
arena, past the slop, and under-zoomed.

A port handle straddles its node's border, so **two different recognisers** see
the two halves of one dot. Every entry point re-checks `_portAt` first:
`_handleScaleStart`, `_handleNodeDragStart`, and the secondary-tap path.
**Which is why every `NodeView` registers its pan**, a node with `draggable:
false` included: it used to register none, and the inner half of its handles
then reached nobody who would ask. `_handleNodeDragStart` stops after the
port check for a node that does not move, so a pan on its body still selects
nothing.

**A drag parked against the edge scrolls the canvas**, for wires, nodes,
groups and the marquee — `edgeScroll` on the widget, an `EdgeScrollConfig` in screen pixels.
Every drag update goes through `_dragTo(local)`, which applies whichever drag
is live and then notes the pointer for `_trackEdgeScroll`; the `Ticker` pans
the camera and calls `_dragTo` again with the *same* pointer, and that second
call is the whole trick. It works only because `_nodeDragOrigin` is in scene
space: `toScene(pointer) - origin` grows as the camera moves under a still
pointer, where a screen-space delta would have needed to be told how far the
camera had gone. The ticker is made in `initState`, not lazily — the first
`createTicker` reads `TickerMode` off the element, and from `dispose` that
lookup asserts. `_dragTo` stops the scroll when it finds nothing to drag, which
is how Escape mid-wire does not leave the camera drifting under a button that
is still down. The marquee rides the same funnel for the same reason the node
does: `_marqueeAnchor` is a scene point, so the corner the sweep began at stays
put in the graph and the rectangle grows to meet the pointer. `_marqueeTo`
reports false while the press is still inside `_marqueeSlop`, and `_dragTo`
stops the scroll then — a click near the edge must not set the canvas moving
before it has become a drag. `edge_scroll_test.dart`.
