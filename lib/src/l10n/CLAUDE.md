# The words

Everything the editor says, through `lib/src/l10n/`. Root: `../../CLAUDE.md`.

## The words

**What the editor says goes through `NodeEditorLocalizations`**
(`lib/src/l10n/node_editor_localizations.dart`), Flutter's
`MaterialLocalizations` pattern: an abstract class,
`DefaultNodeEditorLocalizations` in English, and `.of(context)` falling back
to the default when no delegate is in scope — so a bare editor, and every
test that pumps one, needs nothing.

**Two routes, chosen by whether there is a context.** The menu builders are
pure and stay so: the words travel on `NodeMenuRequest.localizations`, which
`_menuRequest` fills, and a request built by hand is English. Everything
else — the three dialogs, the minimap panel, the comment hint, the group
handle's colour menu — calls `.of(context)` in its own `build`. That is also
why the minimap needs nothing in `_MinimapSlot`: `.of` registers a dependency
on `Localizations`, and a dependent rebuilds when it changes even when the
slot hands back the identical widget. `localizations_test.dart` *a locale
switch reaches the minimap past its slot cache* is the pin; passing the words
in through the slot instead would have needed them in its comparison, and
forgetting would have been invisible.

The rules:

- **A definition's label, category and description are the host's** and
  never pass through here: a definition is built without a context, and the
  host writes them in whatever language it writes everything else.
- **A word a host *may* set falls back to the localizations when it sets
  none** — `MinimapConfig.title` and `sizePresets`, and
  `EditableLinkLabel.editorTitle`. 1.1.0 called those the host's and left
  them English, and a host that set nothing had no way to translate them: a
  config is built without a context, and the default was a literal that
  could not be told apart from a host's own. So the constructor parameter is
  nullable and the field private; the **public getter keeps its type and its
  English**, so code that reads it still compiles, and what is drawn is
  `titleIn(words)` / `sizePresetsIn(words)` / `editorTitleIn(words)`, chosen
  at the point of display. Making the getter `String?` instead would have
  broken every reader. `editorTitleFor` takes the words the way
  `NodeMenuRequest` does — a parameter with the English as its default —
  because the registry has no context either. Equality reads the private
  fields: a config given `'Minimap'` and one given nothing draw different
  things under a German delegate, and `_MinimapSlot` caches on `==`.
- **A preset table's labels are lookup keys, not settings.**
  `zoomCapPresets`, `opacityPresets` and `defaultSizePresets` hold the
  English, and `minimapZoomCapLabel`, `minimapIdleOpacityLabel` and
  `minimapSizePresetLabel` find it by value. Only `sizePresets` is the
  host's to replace, and a replaced list is shown as given.
- **`NodeGroup.defaultName` is data, never a word.** Every Ctrl+G writes it
  into the document and the clipboard; the rename hint quotes it as stored.
- **Numbers are methods.** `minimapZoomCapLabel(scale)`,
  `minimapIdleOpacityLabel(opacity)` and `minimapSizePresetLabel(size)` take
  the value, so a host formats it in its locale; the English reads the label
  out of the preset table, which stays the one source. `cutLinks(count)` is a
  plural for the same reason.
- **A built-in entry is found by `NodeMenuEntryId`, never by its label**, and
  `copyWith` keeps it. The Create submenu's entries are the host's
  definitions and carry none.

A host translates by **extending** the default, never by implementing the
abstract class: a getter added in a minor version then falls back to English
instead of breaking the host's build — so every new string lands in
`DefaultNodeEditorLocalizations` in the same commit.
