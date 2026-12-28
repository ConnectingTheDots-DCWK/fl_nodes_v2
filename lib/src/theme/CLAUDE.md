# Theme: port shapes and link styles

The canvas-wide style choices in `lib/src/theme/` and what drawing them commits to. Root: `../../CLAUDE.md`.

See also:
- `lib/src/painting/CLAUDE.md` (optional): a wire's look, the per-wire half of styling
- `lib/src/geometry/CLAUDE.md` (optional): waypoints, which both styles route through

## Port shapes and port labels

**A handle says what kind of pin it is by its shape**, and
`NodeEditorTheme.controlPortShape` / `dataPortShape` are the setting — one
choice per *kind* for the whole canvas, the way `connectionStyle` is one
choice for every wire. The default pairs a triangle with a dot; a host that
wants the row of identical dots this package drew before sets both to
`PortShape.circle` and nothing else changes.

`PortShape.path` builds every shape on the **circumradius**, which is what
keeps a mixed row level and lets the hit target stay one rule for all of them
— `NodeEditorLayout.portAt` is still a radius about the anchor. A triangle's
*bounding box* is therefore offset towards its tip, and that is the shape
being right rather than the shape being off-centre: the anchor is where the
wire attaches, so the anchor is what sits on the row.

**A triangle points the same way at both ends of a wire.** An input on the
left pointing right is the flow arriving and an output on the right pointing
right is the flow leaving, so a card reads in one direction — which is the
only thing the shape is for. Pointing each one away from its own node was the
first version and puts two triangles nose to nose on a single wire, saying
nothing about which way it runs.

The painter still batches by colour, now by `addPath` rather than by
`addOval`, because the shapes differ per port and a path per colour is still
a path per colour.

**Never by `Path.combine`**, which is what this said until
1.3.2: a union against the batch is a boolean operation against every handle
merged before, so a frame cost the square of the handles on screen. Profile
build, 1280x720: 13 ms of UI thread with 30 nodes in view, 66 ms with 72,
600 ms with 169 — against 0.4, 0.7 and 1.3 with `addPath`. It hid below
`portMinScale`, where nothing is drawn, so the worst of it sat at the zooms a
board is actually worked at. `port_lod_test.dart` holds a bound on it.

**`NodeEditor.portAppearance` overrides the kind's look per port, and it is a
resolver rather than a field on `NodePort`** (ConnectingTheDots-DCWK/fl_nodes_v2#49). The ask was telling an
input that takes several wires from one that takes one, which the kind cannot
say — a wire joins two ports of one kind. A `shape` on `NodePort` would have
entered `==` and the codec, which is the port description trap under *Hooks
a host can hang on*: every document written before it differs from what its
definition now builds, and an autosaving host rewrites files nobody touched. A resolver also
covers a limit the host derives from the graph, which a stored field could not.
It is asked once per handle per paint, the hovered one included so a handle
keeps its shape while aimed at, and `PortsPainter` repaints when the function's
identity changes, as the wires do for `connectionAppearance`. It began as
`portShape` and grew a radius, a colour and `visible` before it was
released, from a host whose joint node — the point two parents' wires meet
at — showed its two handles as overlapping rings on top of its own dot.

- **A hidden handle is still picked**, against the rule under *Level of
  detail* that what is not drawn is not hit: there the user cannot see that
  anything is there, and here the host's body is what they see. It is drawn
  while a wire aims at it, because the highlight is the only thing that says
  where a drop will land.
- **The border stays the theme's** at every radius, so a row of mixed sizes
  reads as drawn with one pen.
- **A larger radius is not in `coversOf`'s reach**, which stays the theme's
  grown radius: a handle much bigger than the theme's, under a card painted
  over its node, can show its rim past the clip. The two shapes
added with it, `square` and `pill`, are sized by eye to the dot's area like
the triangle, the pill a quarter taller than the dot at most so a mixed row
still reads as one size.

**`NodeEditor.portTooltip` is a callback and cannot be anything else.** A
port's `dataType` is a tag the *host* chose — `numberList`, `assetList` — so
the package printing it raw would show an author a spelling that appears
nowhere else in their application. The host is asked instead, and null or
empty means say nothing about that port, so labelling the ports worth
labelling costs no map of the ones you skipped. It is asked on every build
rather than cached with the hover: the answer may depend on the port's own
state, and a stale label over a live handle is worse than one computed twice.

The label is drawn by the package rather than by Material's `Tooltip`, which
wants a widget to wrap and a pointer of its own — a handle is painted on a
canvas with no element behind it, and its hover is already known one layer
up. It is `IgnorePointer`ed, because a label that could be hovered would
chase the pointer off the handle that summoned it.

## Link styles

`NodeEditorTheme.connectionStyle` picks `curved` or `orthogonal` for every wire
at once, and the reason it is one painter with two routers rather than two
painters is that the painter never builds a path: `ConnectionLayout` does,
through `ConnectionPath.build`, and everything downstream — picking, arrows,
the caption midpoint, the emphasis re-stroke, the waypoint handles — samples
the `Path`. A style is a setting the layout bakes in, so it joins
`_settingsHold` and a switch is one full rebuild and nothing after.

The seam is `ConnectionSpan`: one per consecutive pair of `[from, …waypoints,
to]`, a `CubicSegment` in one style and a `PolylineSpan` in the other, both
knowing how to `appendTo` a path. `nearestOnRoute` walks spans and does not
care which; a polyline is projected onto exactly, a cubic is sampled.

**`OrthogonalRoute.legs` is templates, not a search.** Between two stub ends
there are an L each way round, a Z each way round, and the Z again with its
middle leg on a lane level with either end or a stub's clearance past it; the
answer is the one with fewest corners, then shortest, then — at a waypoint —
the one that sets off across the axis it arrived on, then a fixed order that
puts the Z through the middle ahead of the L. One hard filter: no two
consecutive legs anti-parallel, which is what rules out the routes that fold
back over a stub. The clearance lanes exist for one case the others all fail:
a target behind the source *on its own row*, where every level lane lies on
the row the wire would fold on. `orthogonal_links_test.dart` sweeps every side
pair over a grid of ends for that property.

Three things that follow, each in place:

- **Corners are rounded over the whole wire, not per span** — the corner at a
  waypoint has one leg in each span. `PolylineSpan.appendTo` is therefore
  sharp and only `nearestOnRoute` uses it; `build` gathers the corners and
  hands them to `roundedPolyline`, whose radius shrinks on a leg too short
  for it. A conic of weight `√2/2` is a true quarter circle.
- **A waypoint is a corner**, so a handle dragged in this style snaps onto the
  row or column of the point either side of it (`waypointAlignSnap`, screen
  pixels, each axis on its own). Without it a corner one pixel off its
  neighbour draws a one-pixel jog no care with the mouse removes. Curved
  never snaps: a point on a curve has no row to be on.
- **Arrows are squared to the nearer axis** (`arrowsAlong(axisAligned:)`): a
  sample that lands on an arc would otherwise take the arc's slant, and a
  head skewed forty degrees on a right-angled wire reads as a glitch.

No obstacle avoidance, and it is a decision: a grid search costs a grid and a
frame, and the waypoints are how a wire is taken round a card. That is also
why `curved` stays the default — a bezier under a card reads as a swoop where
a horizontal leg under one reads as a mistake. The pending wire in
`OverlayPainter` takes the style too, or a drag would draw one shape and the
drop another.
