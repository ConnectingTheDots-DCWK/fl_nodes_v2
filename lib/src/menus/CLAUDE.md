# Menus

The context menus in `lib/src/menus/`, and the user's verbs they and the shortcuts share. Root: `../../CLAUDE.md`.

See also:
- `lib/src/widgets/CLAUDE.md` (optional): the gestures that open them

## Menus

Context menus anchor to a **zero-sized box at the click point**, never to the
canvas. `MenuAnchor` wraps its anchor in a `TapRegion` keyed to the menu and a
tap inside that region is not an outside tap — anchoring to the canvas made
every click count as "inside" and the menu could not be dismissed at all. A
point has no button to focus either, so the anchor focuses itself on open and
hands off to the first choosable entry; without that the arrow keys never reach
the menu and Escape reaches the canvas instead.

**Submenus are `NodeSubmenuButton`, not Material's `SubmenuButton`.** Material
flips a submenu that would run off the bottom to end at the *top* of its row,
and a panel above its row is one the pointer cannot reach without crossing the
siblings that close it on hover. Ours slides. Everything else stays Material's
— the row, the items, the `RawMenuAnchor` parent/child linkage that makes
Escape and an outside click close the tree — and the one subtle thing in it
is *when* it opens: on the focus a hover brings, not on the hover, because
`MenuItemButton` reports the hover before it takes focus and taking focus is
what closes the previous row's children. The **side** is one answer for the
whole tree, `CascadeSide`, chosen at the root from the widest chain the
entries could open — estimated from the labels, since nothing is laid out
until it opens — because panels deciding one by one zig-zagged: right, then
left over the root when the third level was the wide one.
`submenu_placement_test.dart`.

A wire dropped on empty canvas with `createOnDrop` on **stays drawn until the
Create menu closes**. Only the drag ends at the drop: `_pendingSource` and
`_pendingTarget` go, `_pending` stays, and `_handleMenuClosed` — the host's
`onClosed`, which also takes focus back — clears it however the menu went. A
wire that vanished as the menu appeared read as the drop having failed.

## Nodes a user may not delete or copy

`NodeDefinition.deletable` and `copyable` are on the **definition**, not the
node, and that is the decision to keep. `resizable` set the precedent: what a
kind of node allows is a fact about the kind. The other reason is the codec.
It always writes a value that has a default, so two more flags on `GraphNode`
would have added two keys to every node of every document the next time it
was saved, including every board in `ripple_effect`.

They govern **the user's verbs**, the way `draggable` governs the pointer and
not `applyLayout`. `selection.deleteSelected` and the clipboard check them,
and the host's `removeNodes` does not. Every keyboard and menu path goes
through those two, so neither shortcut table has a case of its own.

- **Cut removes only what it copied**, and only if that may also be deleted.
  A node that never reached the clipboard and was cut anyway would just be
  deleted. `cut` reads what it took off the fresh buffer, whose node ids are
  still the selection's.
- **A frame stays around a node that stays.** `_removeSelected` disbands a
  selected group only when every member went. A member already gone counts as
  gone, which is how the old explicit disband of an emptied frame still
  happens.
- **Paste filters too**, in `_withoutUncopyable`. A buffer copied here never
  holds a refused node, but text on the system clipboard came from somewhere
  else. A frame that held one is dropped, by the same rule a copy uses for a
  frame that is only half selected.
- **A copy that takes nothing empties both clipboards.** The built-in Ctrl+V
  is `pasteFromSystem`, so emptying only the buffer would still paste the old
  copy for any host with a codec. With nothing selected at all, copy still
  changes nothing. That is the ordinary Ctrl+C on an empty selection, and the
  connections-only case keeps its old reason.
