# Model: comments, groups and resizing

The node-like things in `lib/src/model/` and how a node's size is stored. Root: `../../CLAUDE.md`.

See also:
- `lib/src/serialization/CLAUDE.md` (optional): how they are written

## Comments

A comment is a `GraphNode` of a reserved type (`NodeComment.type`), not a model
of its own. That was the decision, and it is the one worth remembering: paint
order, selection, dragging, the marquee, the clipboard, undo and the codec are
all things a node already has and a note needs *unchanged*. A parallel entity
would have meant a second copy of each, kept in step by hand — and the request
was for notes that share the nodes' z-order, which is free this way and
fiddly the other.

What that costs, and where it is paid:

- `graph.nodes` holds notes too. `graph.comments` / `graph.contentNodes`
  partition it for callers that mean one or the other.
- The runner is safe *by accident and by design*: a note declares no ports, and
  a node with no control ports is `isPureData`, so it sits outside the flow and
  nothing pulls it.
- Definition resolution skips it — `resolve` does `if (definition == null)
  continue`, and nothing may register that type.
- `_NodeSlot` swaps in the editor's own builder for a note, so the host's
  `nodeBuilder` never sees one. The builder is a field, not a tear-off read per
  build: the slot compares builders by identity.

The look is hardcoded in `comment_view.dart` and does not read the theme. That
is the ask, not an oversight — a note that picked up the accent colour would
read as one more kind of node. The colours are opaque for a reason: a
translucent slab composites to near-black on the dark canvas and near-white on
the light one, and no single ink colour is readable on both.

**Typing coalesces into one undo step per run**, or `Ctrl+Z` is useless for
anything else. `setCommentText` records only when `_commentBeingTyped` is not
already this note; `_mutate` clears that flag whenever any edit lands and
`_afterJump` clears it on undo and redo, so a run can never swallow an edit
that happened while the caret was elsewhere. `endCommentEdit` is the explicit
close, called when the field loses focus and from `dispose` — a plain field
write, which is what makes it safe from `dispose`, where a commit that
notified would rebuild widgets mid-layout.

The ring of padding is the only drag surface, and that is load-bearing rather
than cosmetic: the text field's recognisers are deeper in the hit-test path and
take any press that lands on them. `comment_test.dart` pins both halves — the
padding drags, the field does not.

## Groups

A group is **not** a node of a reserved type, and the contrast with comments is
the thing to remember. A comment stores a position; a group *derives* one — its
frame is its members' bounding box plus `NodeGroup.padding`, recomputed on
read. Giving it a stored rect would mean rewriting the model on every frame of
every drag, and resolution is explicitly not allowed to move nodes anyway.

- Membership is exclusive and `NodeGraph.putGroup` enforces it rather than
  trusting the caller: two frames claiming one node has no sensible rendering.
- `NodeGraph` prunes membership on every `removeNodes`, and drops a group that
  empties out. The constructor prunes too — an authored or decoded group naming
  a node that is not there would leave a frame stretched around nothing.
- `layout.boundsOfGroup` reads the **spatial index**, not the nodes, so the
  frame cannot disagree with the rects picking already uses.
- `groupsIn` is asked separately from `nodesIn`: two members either side of the
  screen leave a frame crossing a viewport neither node is in.
- **The handle's name ignores the reader's text scale.** The handle is drawn
  in canvas space and zooms with its group, and it is `handleHeight` tall
  whatever the name says — so a name grown by an OS text size of 2.0 lost its
  descenders. Zoom is how a handle gets bigger, as it is for a node a host
  draws; the colour menu opens in a route and follows the reader.

Paint order is in `_buildNodeLayer`: node ids are ranked by their index in the
culled list, each frame is bucketed under the lowest rank among its members,
and buckets are emitted before the node at that index. A frame with no drawn
member falls to bucket 0 — nothing of its own is on screen to be above.

**A selected group floats, and so does everything in it.** `layout` ranks a
node by `selection.nodeIdsWithGroups` rather than by `containsNode`, so
selecting or dragging a frame lifts its members over whatever they were under —
and the frame follows them up for free, being bucketed beneath its
lowest-ranked member. Without that a group dragged onto other nodes disappears
under them and has to be moved somewhere else before you can click what it is
now covering. The expansion is asked for **once per sort** rather than inside
the comparator: with a group selected it allocates, and a comparator would
build it O(n log n) times. `nodeAt` ranks the same way, or what is drawn on top
is not what a click lands on.

**The frame is `IgnorePointer` and the handle is not.** That one line is what
makes "clicking a node does the usual thing" true without a single case in the
node path, and it is why the marquee still works over a group.

`GestureDetector.onDoubleTap` is **not** used on the handle, for the reason
`NodeView` already documents: a `DoubleTapGestureRecognizer` in the arena holds
every single tap for the double-tap timeout, including taps meant for the
colour menu nested inside it. The handle synthesises the double tap the same
way `_NodeViewState` does. This was caught by the colour-menu test failing to
open the menu at all.

Selecting a group deliberately does **not** select its nodes.
`selection.nodeIdsWithGroups` is the expansion, used by delete, cut, copy, drag
and paint order — and by nothing else. `selectAll` leaves groups out on purpose — including them would
delete each group's contents twice, once through the nodes and once through the
frame.

### The aliasing bug this surfaced

`NodeEditorSelection._apply` takes three sets, and callers express "keep what
you had" by passing the live internal set straight back in. It used to do
`_connectionIds..clear()..addAll(connectionIds)` — clearing the very set it was
about to read. Ctrl-clicking a node had always been silently dropping the
connection selection; adding a third set made it visible, because widening a
group stopped working. `_apply` copies all three before clearing anything, and
`controller_test.dart` pins it.

## Resizing a node

**A node's bottom-right corner resizes it when its definition says
`resizable`.** The grip is `CornerGrip`, the minimap's own drawing, and the
last `NodeView.resizeGripSize` square of the node; it carries **no recogniser
of its own**. The node's one pan recogniser reads where the press landed and
reports a resize or a drag, because two pans over one press is an arena
question with no memorable answer. The corner's `MouseRegion` is only for the
cursor and is translucent so a host control at the edge still gets its press.

Width is the node's; height is a **floor**, `GraphNode.minHeight`. The box is
`sizeOf`, the ports are placed against `anchorSizeOf` — the declared height,
or the measured one — and the difference between the two is the room somebody
dragged open below the rows. Anchors are fractions of the declared height on
purpose: a card's handles must stay on the rows they were wired to however
tall the card is made.

A measured node is built inside a `ConstrainedBox` at
its floor, so its content decides and the two sizes agree. A definition that
wants the room *used* reads the floor in `resolveHeight`. `_handleNodeResize*`
bracket the drag in one history transaction, pull the dragged *edge* onto the
grid (see *Snapping*), clamp to `resizeFloor`/`maxWidth`/`maxHeight` and clear
the floor when the drag comes back to the natural height. `node_resize_test.dart`.
