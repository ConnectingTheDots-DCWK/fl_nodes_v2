# Controller: runs and emphasis

What `lib/src/controller/` tells a host while a graph runs, and the focus it can lay over one. Root: `../../CLAUDE.md`.

See also:
- `lib/src/definition/CLAUDE.md` (optional): `guard`, `onEdit` and the other hooks on the controller
- `lib/src/geometry/CLAUDE.md` (optional): `snapToGrid` and how a move snaps

## Watching a run

`runner.onEvent` and `runner.tracePayloads`, a listener and a switch, null and
false by default. The listener is handed a `GraphRunEvent` for everything a
run does: `RunStarted`, a `NodeStarted`/`NodeFinished` pair per turn,
`MemoHit`, `DiagnosticRaised`, `LogEmitted`, `RunFinished`.

`GraphRun` already
says afterwards what a run did and `notifyListeners` says that a node's state
moved; this says what is happening while it is, in enough detail to draw a
debugger from. The package draws no debugger and keeps no log — the same
division as the layout seam: it supplies what a host cannot get for itself and
the host decides what to make of it.

**Typed events, never strings.** Which lines a log is made of is the host's
decision, and a package that formatted them would have made it. The hierarchy
is sealed so a host's `switch` is exhaustive and a new kind of event is a
compile error in the host rather than a line that never prints. Nothing in an
event is derived from a Dart type: a `GraphTraceValue` carries the port's
`dataType` *tag*, because `runtimeType` is renamed in an obfuscated build and
a debugger that printed it would read fine in development and fill a bug
report with garbage in the field.

**Payloads are withheld by default, and the threat is the sink.** A listener
is in-process code that can already read every value off `GraphRun.values`;
hiding values from it protects nothing. What `tracePayloads` governs is what an
event *carries*, because an event is what gets written to a file, pasted into
a report or shipped in a support bundle — and a value on a wire was produced by
a node body the host did not write, so it is the one thing in a trace whose
sensitivity the host cannot vouch for. Off still reports that a value flowed,
between which ports, with which tag: `WithheldPayload` rather than nothing. A
wire nothing was written on is `AbsentPayload`, distinct from a `PresentPayload`
holding null, which a node is entitled to emit. `NodeExecutionContext.log` is
**not** gated: what an executor logs is its author's deliberate choice, which
is exactly what a value on a wire is not.

**A cancelled turn reports no outputs.** `commit` declines to publish the
writes of a node the run was cancelled under, and the trace shows what the run
published — a debugger that showed a value the next node never saw would be
lying about the run it was watching.

**`MemoHit` exists so a value never appears from nowhere.** A pure node read
twice runs once; without the event the second consumer's inputs would trace
back to no turn at all.

**The listener is synchronous, and every event lands before the notification
that follows it**, so a host that rebuilds from `notifyListeners` finds its
recorder already up to date. It is read once at the start of a run, like the
definitions, so a listener swapped mid-run does not see half of one.

**`emit` takes a builder, not an event.** `NodeStarted` walks every wire into
the node; with no listener attached the walk must not happen, and a builder
that is never called is how it does not. An unobserved run costs a null check
per event and nothing else.

**A listener that throws is reported and the run goes on**, through
`FlutterError.reportError` with `library: 'fl_nodes_v2'` — the idiom the
context menus already use. That is deliberately unlike `guard` and `onEdit`,
which propagate: those throw on the host's own call stack between edits,
whereas a listener throwing mid-run would take the `GraphRun`, and every turn
before it, down with a formatting bug.

`GraphRunRecorder` is the ten lines every host and every test would otherwise
write — a list and a `call` — and it is a fixture, not a sink. The `watching a
run` group in `runner_test.dart` pins all of the above.

## Emphasis

`controller.emphasis` is a **focus**: a set of nodes and connections that stand
clear of a scrim washed over everything else. It is how a host answers a
question *about* the graph — every route between two nodes, everything one
value reaches — without editing the graph to say it.

**It is beside `selection`, and for the same three reasons.** No undo entry, no
serialisation, no trip through `_mutate`: it is where the user is looking
rather than something they authored. `guard` cannot refuse it, which is the
point — a read-only canvas is exactly where a focus is most wanted.

**Why it is on the controller and not on `NodeEditor`.** `layout.nodeAt` and
`layout.nodesInPaintOrder` rank through one function. A widget-level input
could reorder what is *painted* without reordering what a press *lands on*,
which is the drift the layout already warns about. The other half of it: the
editor listens to the controller already, so a host never has to rebuild
`NodeEditor` to show a focus — the one thing this package asks a host not to do,
and there is a test that a focus builds no node body.

**A focus wins outright over the selection** in `_raised`. Union was the
obvious implementation and is wrong: a selected node floating above the scrim
is exactly what the scrim promises will not happen, so one stray click would
undo the effect.

**Two maps, not one.** `nodes` and `connections` are independent because the
first consumer needed a run of flow that passes *through* a node it does not
want to show: tint the wires either side, leave the node out, and the coloured
run reads as continuous across a card that is still dimmed. Membership lifts,
the value tints, and a null value lifts without tinting.

Three things about the rendering, each already paid for:

- **The lifted wires are redrawn above the scrim, not recoloured in place.**
  `ConnectionsPainter` is layer 1 and the whole node layer is layer 3, so every
  wire is *under* a scrim painted inside that layer — a forced colour there
  would simply be washed out. `EmphasisPainter` sits in the node layer's own
  stack immediately below the first lifted card and re-strokes them from
  `ConnectionLayout`'s cache, which was built for the layer underneath and is
  already warm. `arrowheadsPath`/`arrowheadSize` are shared with
  `ConnectionsPainter` rather than copied.
- **The halo is painted behind the card**, which is what makes any of this
  possible at the package level: a host's node widget is opaque and untouched,
  so `NodeRenderState` and `_NodeSlot`'s comparison tuple both gain nothing.
  The theme carries `emphasisRadius` rather than reading a node radius, because
  the package has none — how round a card is belongs to the host.
- **A handle under the scrim is neither drawn nor grabbable.** `PortsPainter`
  paints above the whole node layer, so a dimmed card would otherwise keep a
  row of bright dots on top of the wash; `layout.portAt` skips the same nodes,
  because one condition gates drawing *and* hitting — the rule `portMinScale`
  already follows.

`emphasis._prune` runs after every mutation **and** in `_afterJump`. Undo and
redo do not pass through `_mutate`, and a focus is not in the document, so
nothing else would take a halo off a node that has gone.

Connection captions are deliberately **not** redrawn above the scrim, which is
why the default `scrimOpacity` is 0.62 rather than opaque. A focus that erased
its surroundings would answer "which routes are these" by throwing away the
board they run across.
