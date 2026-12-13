# fl_nodes_v2: the rendering architecture

What every change under `lib/` rests on: rebuild isolation, painting over building, and what the caches key on. Root: `CLAUDE.md`.

See also:
- `lib/src/widgets/CLAUDE.md` (optional): the gestures over the canvas these layers serve

## The one architectural decision

fl_nodes, the predecessor, isolated rebuilds with a `MultiChildRenderObject`.
It worked and it fought the framework: native channel synchronisation broke,
which made text fields inside nodes impossible.

The same isolation is available one layer up. **`Element.updateChild`
short-circuits when `child.widget == newWidget`** — identity, for a default
`Widget`. Hand back the *same widget instance* and the subtree is skipped
without building. That is the whole basis of `_NodeSlot` in
`lib/src/widgets/node_editor.dart`: one slot per on-screen node holding its
`NodeView` instance and its callbacks, handing the same instance back when its
inputs are unchanged.

**The callbacks must live in the slot.** A closure is the one input that cannot
be compared against the last one, so a closure rebuilt per frame makes every
node look different and gives the whole thing back.

### The trap a host falls into

**Do not rebuild `NodeEditor` on every controller notification.** It listens for
itself. Wrapping it in a `ListenableBuilder` on the same controller hands it a
fresh `nodeBuilder` every frame and every node rebuilds. The demo did exactly
this and it cost 59 ms a frame at 500 drawn nodes where it now costs 5. Wrap the
parts that read controller state, not the editor. `example/lib/main.dart` has a
comment at the seam saying so; leave it there.

`test/rebuild_isolation_test.dart` pins this. Watch it: the isolation is
invisible when it breaks — everything still works, just slowly.

**A node body is told which of its ports have a wire on them**
(`NodeRenderState.connectedPorts`, and `isWired(portId)` over it), so a host
can draw an editor for a value only while nothing is supplying it. It is the
one piece of state a body gets that is *not* a fact about the node itself, and
it costs nothing only because `_connectedPorts` hands back the very set it
handed back last frame wherever a node's wiring did not move — so drawing one
wire rebuilds the two nodes it touches and no others, and dragging a wired node
rebuilds one. Contents-equality at the slot would give that back; the
comparison there is `identical` on purpose.

| per frame, 36 nodes drawn | before | after |
| --- | --- | --- |
| Node bodies built while dragging one node | 26 | 1 |
| Node bodies built while panning | 36 | 0 |
| Node bodies built when the selection changes | 36 | 2 |

## Why things are painted rather than built

Connections, port handles, the grid and the overlays are painters. Beyond the
obvious cost, this is what makes level of detail *within* a layer a
paint-time condition — an `if` inside a painter, as `portMinScale` and the
caption threshold are. The nodes themselves are widgets, and taking them away
past a zoom is its own section: *Level of detail*.

- **The grid is a fragment shader** (`lib/shaders/grid.frag`) — one `drawRect`,
  cost per pixel rather than per line. `GridPainter` falls back to lines if it
  fails to compile.
- **Port handles** were forty-odd render objects each. `PortsPainter` batches
  them by colour; `NodeEditorLayout.portAt` answers every press. A handle
  is drawn above every card, so one under a card painted over its own is
  *clipped out of* that card rather than drawn beneath it — see *Handles
  under a card*. Both read
  `NodeGeometry`, so what is drawn and what is picked cannot drift apart.
  `NodeEditorTheme.portMinScale` (0.25) gates drawing *and* hitting with one
  rule — an invisible dot that still starts a wire is worse than one plainly
  not there yet.
- **Curves batch by colour** into one `Path` per colour. Direction markers are
  sampled once when the curve is built (`ConnectionGeometry.arrows`), never
  measured per frame.

## Handles under a card

The ports layer sits above the whole node layer so a handle reads over its
own card's border and over any card beneath it. A card painted *over* the
handle's node has to cover it, though, or the lower node's dots float over
the top card and win its presses (ConnectingTheDots-DCWK/fl_nodes_v2#29).

**Clipped, not interleaved.** Drawing each node's handles in the node stack
right after its card would get the order for free. But it costs a painter per
node, it splits the batch, and it means the scrim rule and the hover growth
have to be redone per slot. Instead `layout.coversOf(node, reach:)` returns
the boxes of higher-ranked nodes near a node's handles, and the painter draws
that node's handles under a `ClipOp.difference` clip of each. Nodes with no
covers batch as before, and overlap is the exception. The answer is memoised
until `revision` or the raised set moves, so a pan, which repaints the layer,
costs lookups and no queries. A node with no ports is never asked. Group
frames are not covers, being beneath their members and pointer-transparent.
Comments are covers.

**`portAt` applies the same rule**: it skips a candidate whose owner ranks
below the node under the pointer. The check sits inside the loop, so a
covered handle nearby cannot shadow a visible one farther off. Every press
path asks `portAt`, so nothing else changed. `PortsPainter` repaints on the
selection revision too, because selecting a node raises it and changes which
card covers which handle.

**This needed paint order to be a total order, and it was not.** `_rank` was
raised-or-not. `_inPaintOrder` sorted the spatial hash's survivors with an
unstable sort, and `nodeAt` broke ties by hash iteration order, so two
overlapping unselected nodes could be drawn one way and picked the other. The
tie-break is now **document order** (the user's call): the node map keeps
insertion order through `putNodes`, so a dragged node keeps its rank and the
newest is on top. The rank is one int, raised nodes offset by the node count.
`_documentOrder` is cached on the map's identity and rebuilt on every drag
frame, because `putNodes` replaces the map. Measured, it costs nothing visible
at 2000 nodes. If it ever does, carry the order across while the key set is
unchanged. `port_occlusion_test.dart` uses forty nodes because Dart's sort is
an insertion sort, and so stable, up to thirty-two.

## Caches, and what they key on

`ConnectionLayout` builds bezier paths once and keys on the controller's
`revision` — which moves for edits but not for viewport changes, so panning and
zooming invalidate nothing.

A drag moves the revision on every pointer event, so that alone is not enough.
Each curve also remembers its two endpoints and keeps its path when they have
not moved. **Captions are re-derived every pass regardless**: a caption comes
from a port's *label*, which lives on a node and changes without anything
moving. That bug was caught by a test showing `Expected: 'Out 7' Actual: 'Out 0'`.

`NodeEditorState._connectedPorts()` keys on the **connections map identity**,
not on `revision`. Keying on revision was a real bug: node moves bump revision,
so the memo missed on every drag frame (26.4 → 0.7 node bodies per frame). It
also reuses the previous `Set` instance for any node whose set is unchanged —
a fresh `Set` is never `identical`, and that alone rebuilt every node.

| | rebuild every frame | cached |
| --- | --- | --- |
| Connection geometry | 4055 us | 0.02 us |
| Hover pick | 2627 us | 0.5 us |
| One pass while dragging (4928 links) | 4368 us | 750 us, 2 curves rebuilt |
