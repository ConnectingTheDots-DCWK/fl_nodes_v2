# Definitions and host hooks

The hooks a host hangs on the controller and the definitions in `lib/src/definition/`. Root: `../../CLAUDE.md`.

See also:
- `lib/src/controller/CLAUDE.md` (optional): the run listener, the other host-facing seam

## Hooks a host can hang on

`guard` and `onEdit` on the controller, both null by default. `_mutate` is the
single funnel every edit goes through, so both live there and neither can be
bypassed by adding a method later — which is the reason the parameter is
positional and required rather than optional: a new mutator that forgets to say
what it is doing does not compile.

**`guard` is synchronous and refusing is silent.** The controller cannot hold a
graph half-changed while a dialog is open, so a host that needs to ask
something refuses, asks, and calls the mutator again. The editor has nothing to
add to a refusal — the host already knows it refused.

**A connection validator is handed the default, not replaced by it.** It used
to receive `(graph, from, to)` and its answer stood alone, so a host adding one
rule silently dropped the duplicate, capacity and `portsCompatible` checks —
the README's own example called `portsCompatible` on ports the callback never
received. `ConnectionCheck.allowedByDefault` is the package's verdict, a
`late final` so a validator that ignores it pays nothing on the drag path where
`canConnect` runs per hovered port. Anding it in adds; not reading it
replaces, deliberately and visibly. Direction, presence and self-connection
are never the validator's: `_normalize` refuses those first, because a pair
that is not one output and one input is not a question about the domain.

**A pasted wire is asked what a drawn one is.** A fragment can come from
clipboard text — another document, another build, a hand edit — and `paste`
used to put its wires in directly. Now `_admitted` judges them against the
graph *after* resolution, because under `PortStorage.foreign` the text holds
no family ports and a variadic family derives its exits from the very wires
being judged; then admits them one at a time, so two that each fit a port
alone cannot fill it past its limit together. A refused wire stays behind and
its nodes still arrive. `_mutate` resolves again afterwards, which is a second
pass on paste and nowhere else.

**Neither hook sees undo or redo.** `history.undo()` sets `_graph` directly and
calls `_afterJump`; it does not go through `_mutate`. That is correct rather
than an oversight: undo restores a graph the hooks already saw, and a host that
vetoed a delete would otherwise be unable to redo one it had allowed. It does
mean a host tracking whether a particular node still exists has to *listen* as
well as guard — `ripple_effect` does exactly that for the node a paused
campaign is checkpointed on.

The guard is consulted before definitions are resolved. Resolving first would
mean a refused edit had already done the expensive half of the work against a
graph about to be discarded.

**`applyLayout` and `onMeasured` are the auto-layout seam, and the algorithm is
deliberately not here.** Which picture a graph should make is a question about
what the nodes mean, and this package does not know. What it can supply is the
two things a host cannot get for itself — the size each node is really drawn
at, and one edit that places the lot.

`applyLayout` **ignores `draggable` where `moveNodes` honours it.** That is the
whole reason it is a second method rather than a flag on the first: the flag
says whether a *pointer* may push a node, which is a different question from
whether an arrangement may place one, and a read-only canvas — where nothing is
draggable — is exactly where an automatic layout is most wanted. A flag threaded
through `moveNodes` would read at every call site as if it were a choice.

It goes through `_mutate` like everything else, which has one consequence worth
knowing before debugging it: **a host that freezes a canvas with
`guard = (_) => false` freezes its own arrangement too.** Arrange first and
freeze after, or make the guard read a field the host can lower for the length
of a rebuild. `applyLayout` returns false rather than pretending, which is what
makes that visible instead of mysterious.

`ConnectionLabel.maxWidth` is public for the same reason and is the third of
these: a caption sits at the midpoint of a curve and is capped at that width,
so the gap a layout leaves between ranks is *derivable* rather than tuned by
eye. A host guessing it draws captions over its own nodes.

`onMeasured` finishes the sentence `hasUnmeasuredNodes` starts. Knowing to wait
is no use without being told the wait is over, and `notifyListeners` cannot say
it — it fires for every edit and every measurement, so a host watching it
re-asks each time and has to remember the previous answer. It fires on the
transition, after the notification rather than before it: a host that arranges
from there mutates the graph, and doing that midway through announcing a
measurement would have listeners reading a graph that is about to move.

**`descriptionBuilder` is the third hook of that shape**, beside `portTooltip`
and `onEditConnectionLabel`: the package holds a description, and the host
decides what it is written in. A definition's `description`, a port's and a
field's are all plain strings, because whether they are prose or Markdown is
not the package's business — and the alternative, rendering Markdown here,
means a dependency on a Markdown renderer that every consumer pays for one
read-only dialog. The default is `SelectableText`; a host that writes Markdown
hands over its own body with its own styles, its own link handling and its own
extensions already in it.

**A port's description is outside `==`, `hashCode` and the codec, and that is
load-bearing.** Ports are serialised, and resolution keeps the node it already
has when `listEquals` says the ports it would build match the ones on it. Put
prose inside equality and every document written before the prose existed
differs from what its definition now builds — so opening one rewrites every node
in it, and a host with an autosave writes a file nobody edited. Serialise it
instead and the same sentence is copied into every document holding the node.
So it is stamped on by the family that builds the port and read from there; a
port that came off a disk carries nothing. `test/node_description_test.dart`
pins both halves, the last test being that regression written down.
A **field's** description is neither serialised nor excluded, because a field
declaration never leaves the definition — a node stores the value under its key
and nothing else.
