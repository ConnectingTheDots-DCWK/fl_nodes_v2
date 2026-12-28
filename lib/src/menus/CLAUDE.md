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

**The Create menu's search field is an entry, `NodeMenuEntry.search`**, not
an option on the host or a widget slot, so menus stay data: a host asserts
on it, relabels it or drops it with a `where`, and it works the same at the
root of a dropped wire's menu as at the head of the right-click submenu.
`buildMenuChildren` hands a list that holds one to `MenuSearchField`, which
draws the list as it was until something is typed and then every enabled
leaf beneath it, flat. Three traps it paid for:

- **The menu's arrow keys are bound nearer the field than the app's text
  ones**, so the field re-establishes `DefaultTextEditingShortcuts` around
  itself; without it Left walked out of the submenu instead of moving the
  caret. Down is the one arrow the field gives away, to the next row.
- **Focus leaving a row closes its parent's other submenus** — Material's
  `MenuItemButton` does it — and a touch press brings the row no focus, so
  a field tapped into closed the panel it was in. A press now opens a
  submenu the way a hover does: focus to the row, and the focus delivers the
  panel. A test that opens a submenu with a touch tap and then focuses
  something inside it is testing this path, not a mouse user's.
- **Enter chooses through the button**, `ActivateIntent` on the first
  match's focus node, so the whole tree closes as it does for a click.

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
