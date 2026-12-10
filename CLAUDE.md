# Working on fl_nodes_v2

A node graph editor for Flutter. Standalone package; it will be consumed as a
git submodule by the apps that use it, `ripple_effect` first.

The public surface is in [`README.md`](README.md), which pub.dev shows. The
reasoning lives in the module files beside the code, loaded when you work
there; a section cited in italics (*Snapping*) is a heading in one of them.
Generic conventions come from the ctd plugin and are not repeated here.

## Where things live

| File | Sections |
| --- | --- |
| `lib/CLAUDE.md` | The one architectural decision; why things are painted; handles under a card; caches |
| `lib/src/widgets/CLAUDE.md` | Gestures, edge scrolling |
| `lib/src/menus/CLAUDE.md` | Menus; nodes a user may not delete or copy |
| `lib/src/controller/CLAUDE.md` | Watching a run; emphasis |
| `lib/src/definition/CLAUDE.md` | Hooks a host can hang on |
| `lib/src/geometry/CLAUDE.md` | Snapping; waypoints |
| `lib/src/theme/CLAUDE.md` | Port shapes and port labels; link styles |
| `lib/src/painting/CLAUDE.md` | Level of detail; a wire's look |
| `lib/src/model/CLAUDE.md` | Comments; groups; resizing a node |
| `lib/src/l10n/CLAUDE.md` | The words |
| `lib/src/minimap/CLAUDE.md` | Minimap |
| `lib/src/serialization/CLAUDE.md` | Serialisation |
| `test/CLAUDE.md` | Testing notes |
| `benchmark/CLAUDE.md` | The trap that is not this package; zoomed out |

## Verifying a change

```sh
bash tool/check.sh                                      # format, analyze, both test suites; what CI runs
fvm flutter test benchmark/node_editor_benchmark.dart   # model, 5000 nodes
fvm flutter test benchmark/widget_benchmark.dart        # one frame of interaction
fvm flutter test benchmark/zoom_benchmark.dart          # zooming out, level by level
fvm flutter test benchmark/sketch_benchmark.dart        # laying out and drawing sketches
(cd example && fvm flutter run -d linux)                # nothing replaces looking
```

The example is not a sample; it is the only thing that exercises the editor
end to end, so its tests run with the package's on every check.

## House style

Test helpers are declared before first use. Doc comments on public API; a
`///` on a field that just restates its name is noise.

## Known costs

- `NodeGraph.putNodes` copies the immutable node map: ~390 us per frame while
  dragging at 5000 nodes. Removing it means trading the immutable snapshot for
  in-place mutation with copy-on-checkpoint, and the model's guarantees with it.
- Resolution cannot change a node's `position`, `width` or `draggable`.
  Position is user state and would fight the drag path; width is a plausible
  future `resolveSize`. `NodeDefinition.defaultWidth` is only a seed for
  `instantiate`.
- Comments size themselves to their text and group frames size themselves to
  their members, so neither is resized by hand; a node with a `resizable`
  definition has a corner grip.
- Groups do not nest, and a node belongs to at most one. Both are enforced in
  `putGroup` rather than left to the caller.

## Releasing

Bump `version` in `pubspec.yaml`, turn `## Unreleased` into `## <version>` in
the CHANGELOG, merge, then run **Actions → publish** on the default branch. It
tags `v<version>`, cuts the GitHub release with that CHANGELOG section as its
notes, and publishes to pub.dev with GitHub's OIDC token, so no credential
lives anywhere. Pushing a `v*` tag, or creating a release in the UI, only
publishes. `.github/workflows/publish.yml` says why it dispatches itself on
the tag, and what pub.dev's admin page must allow for that.
The cut also moves `_packageStamp` (see *Serialisation*).
