# Painting: level of detail and a wire's look

How `lib/src/painting/` draws sketched nodes and styled wires. Root: `../../CLAUDE.md`.

See also:
- `benchmark/CLAUDE.md` (optional): the *Zoomed out* numbers level of detail was decided against

## Level of detail

Past `NodeSketches.below` (0.25) a node is not built: `SketchPainter` draws it
from a `NodeSketch` the host described. Everything here was decided against
the *Zoomed out* numbers and a throwaway demo on a real Ripple board.

**No snapshot tier.** An image of each card captured as it left full detail
was indistinguishable from the card, and cost what a painted sketch costs to
draw — but it is memory per card at screen resolution, needs capturing a card
that was never on screen, and goes stale whenever the card does. The step it
covered, 60% down to 25%, is where built cards are already cheap.

**The host describes, the package draws.** The package cannot know what a node
looks like, so a sketch is data: a fill, a border, a halo, and boxes, bars and
`SketchText` in the node's coordinates. Text is the host's words and style and
the package's measuring — `TextPainter` line metrics, one bar per line over the
x-height at the text's colour times `sketchInk` (0.42) — which is what makes a
sketch line up with its card so the switch is hard to see.

**One switch, and parts fade.** There was a two-threshold design with a Blocks
tier; the user picked one switch with every part dropping out on its own
instead (`sketch_painter.dart` has the constants):

- a border under half a pixel goes; a corner under a pixel is squared;
- a box or bar under a pixel is drawn **one pixel thick at proportionally
  less alpha**, and goes under a third of one. The first cut dropped bars at
  1.5 px, which at 21% took every 11.5 px subtitle off the example's cards at
  the very zoom they stopped being built — exactly the jump this exists to
  avoid. Drawn at their real thickness they would shimmer instead, because
  triangles are not anti-aliased: a sub-pixel bar lights a row or none
  depending on where it lands;
- under 3 px on its short side a node is one box in `ResolvedSketch.flat`, its
  fill with every box mixed in by area, so a header band still tints the dot.

**One `drawVertices`, in paint order.** Batching by colour into a path each is
fewer draws but paints every node's bars over every node's body, so the card
underneath shows its text through the card on top. Triangles in one list keep
the order exactly. The buffer is shared and refilled, corners take 1, 2 or 4
segments by their size on screen, and the shape visitor is a callback, not a
`sync*` — each of those halved what was left of the frame
(`benchmark/sketch_benchmark.dart`: 13.7 -> 6.1 ms at 25% over 2592 Ripple-sized
cards in JIT). Rings — selection, the drop target, a halo — are stroked and
anti-aliased on top, with a floor in screen pixels so they stay rings.

**Laying out costs ~0.1 ms a card, and is spread.** It is the engine's text
layout, so AOT barely helps; a screenful at the switch was a stall. A frame
spends at most 4 ms, a node whose sketch is not ready **stays built**, and from
1.6x the threshold down sketches are laid out ahead of the switch. Estimating
line breaks instead would have been cheap and would have lost the bars lining
up. The cache keeps a node's bars when it is a new instance whose sketch comes
out equal — a node that only moved — and is keyed on the sketcher's identity,
which is why the notes' sketcher is held per canvas colour like
`_commentBuilder`.

**What stays built**: dragged and resized nodes (unmounting ends the gesture)
and the node holding the primary focus, found by `NodeView` above the focused
context. A sketch has no widget, so the canvas answers its presses through
`_sketchedNodeAt` — a node under the pointer with no slot. Touch still pans.

**Layering.** With anything sketched, frames go first and all together — a
sketch is one layer for many nodes, so there is no slot between two of them for
a frame — then a band below the scrim and a band lifted above it, each its
sketches and then any built nodes over them.

**The switch is dithered** (`NodeSketches.dither`, 0.08 of zoom above
`below`): across that range the cards stay built and their sketches are
drawn over them through a 4x4 ordered-dither mask, covering from nothing at
the top to all of it at `below` less the hysteresis, where the cards go.
It was the host's ask after seeing the switch on real boards. A dither and
not a crossfade for two reasons: fading the cards is a `saveLayer` per card,
and fading the sketch lets a card's text show through the sketch's
translucent bars. The mask is one `ImageShader` on the same single
`drawVertices`, under `BlendMode.modulate` — the vertex colours are `dst`,
the paint is `src` — so it costs a shader and nothing else. It is mapped
back through the scene's scale and offset to one texel per physical pixel,
so it stays fixed on the screen and the cards slide under it rather than the
pattern crawling with them. A dithered sketch draws no rings: the built card
under it draws its own selection. A node mid-drag or mid-resize is never
dithered, and sketches are laid out ahead of the range as well as of the
switch.

**Coming back in**, `mountsPerFrame` (48) new slots a frame, nearest the view's
middle first, the rest as sketches; a document's first build is whole. On the
bench card this is a wash — it builds in microseconds, so 648 at once was one
10 ms frame — and the number exists for cards that are not cheap.

| profile, 2560x1348, 10,000 nodes, `BODY=replica`, p50 panning | raster | with `SKETCH=on` |
| --- | --- | --- |
| 19%, 1634 drawn | 28.5 ms | 2.9 ms |
| 15%, 2592 drawn | 47.2 ms | 4.9 ms |

Build at 15% is 6 ms either way: what is left is culling and the cache walk
over 2592 nodes, not the widgets.

## A wire's look

`NodeEditor.connectionAppearance` is the host deciding how each wire is
drawn, and it is a resolver for the reason `portTooltip` is a callback: the
answer is a fact about the host's types, and the first consumer's colours
are *derived* — a generic port takes the colour of whatever is wired to it,
refreshed through `revalidate()`. Stored on the connection, every such change
would be an edit in the history or a `replaceGraph` that clears it. Legacy
fl_nodes had this as a per-port `linkStyleBuilder`, and v2 forgot it.

- **Curve type is not in it.** `connectionStyle` stays one choice for every
  wire, because the router, picking and arrows rely on that.
- **One function decides a stroke**, `connectionStroke`, for
  `ConnectionsPainter` and for `EmphasisPainter`'s redraw above the scrim, or
  a lifted wire changes colour as the focus lands on it. Hover, selection and
  a focus tint still win: a highlight is the editor speaking. A selected wire
  is drawn at the wider of the host's width and the theme's.
- **The batch key is the stroke**, `(color, width, dash)`, so a graph that
  styles nothing is still one path.
- **Arrows are the wire's, not the canvas's.** `ConnectionAppearance.arrows`
  rides beside the stroke in `connectionLook`, never in it: a marker drawn or
  not changes nothing about the line, so putting it in the batch key would
  split one path into two for no reason. Both painters read it, and so does
  the highlight layer — selecting a wire must not give it the arrows it was
  refused. A theme-wide off switch was the alternative and lost: one graph
  may hold wires that need their direction and wires that do not.
- **Dashes are in scene units and cut once**, `ConnectionGeometry.dashedPath`,
  memoised on the geometry, which is replaced when the curve moves.
  Screen-space dashes would be re-cut on every zoom. Below the detail zoom a
  dashed wire draws solid: the dashes would be a pixel long.
- **State outside the graph repaints through `connectionAppearanceRepaint`**,
  a `Listenable` handed to `ConnectionsPainter` and `EmphasisPainter` as
  their `repaint`. It is an extra trigger beside `shouldRepaint`, not a
  replacement for it — the hover and the marquee still arrive by rebuild,
  which is why *Minimap* says these painters cannot rely on a listenable
  alone. Before it, the only way to re-ask the resolver about a host's state
  was a new closure, which the doc comment tells a host not to pass.
- **The minimap and the pending wire ignore it.** The minimap is a panorama
  in one colour, and the pending wire has no far port and already uses its
  colour to say whether a drop is valid.
