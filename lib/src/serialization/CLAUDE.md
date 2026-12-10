# Serialisation

Documents, versions and migrations in `lib/src/serialization/`. Root: `../../CLAUDE.md`.

## Serialisation

Ports and declared fields are derived and could be dropped from a document,
but **are stored by default**. That is only safe for a family that is a pure
function of the node's `data`: the demo's `fanOut` derives its exits from
*which exits are wired*, and on load there are no ports yet to count, so a wire
saved onto `exit_1` would find nothing to land on. `PortStorage.foreign` is the
opt-in for a host that has checked every family against that condition.

Optional values are omitted when null and the decoder guards on absence; values
with a default are **always written**, because omitting a value equal to
today's default is how changing that default later silently reinterprets every
document already written.

An unknown node type is not an error. It decodes to an ordinary `GraphNode` and
round-trips untouched — a document you cannot open is worse than a node you
cannot edit.

**`GraphNode.metadata` is the package's key on the node, not a host field in
`data`.** It is what a host's *user* writes about a node — beside `data`
because `data` is what a definition shapes and `seedAndPrune` may take an
unknown key away, and nobody's notes should be a definition's to prune. The
editor never reads it, resolution never sees it, and `setNodeMetadata` is the
one mutator. It is the third thing written only when non-empty and read absent
as empty, after `meta` and `groups`, and it made the bargain `minHeight` made
in place of a `version` bump: an **older build re-saving a document drops it
silently** while everything else survives. That was accepted rather than
overlooked, because the alternative stamps a new envelope version on every
document the new build touches, metadata or not, and refuses them all
everywhere else. It is read through `_readValue` rather than `_readMap`, which
is the difference between a top-level key called `$type` round-tripping and
not — the wrapper `_encodeMap` puts on such a map is only taken off by the
value reader. (`meta` and the field buckets go through `_readMap` and do not
unwrap it; nobody has hit that.)

**There are two version axes and they are not interchangeable.** `version` is
this package's and governs the envelope: nodes, connections, groups, ports.
`schema` is the *host's* and governs what a node's `type` means and what the
keys in its `data` mean — which the package carries and never interprets, so it
is the only axis that can express a host's field being renamed or two being
folded into one. The line to hold: nothing in `lib/` may read a `schema` number
to decide anything, or the second axis has become a slower copy of the first.

The predecessor had both and the rewrite kept only the field. `app` survived as
a string that is written, read back and never interpreted, and the chain stayed
keyed on the package's integer — so `upgrade` ran `from` to `target` with
`target` always `1`, and a host-supplied `migrations` chain was unreachable
code rather than merely unused. That is what `schemaVersion` and
`schemaMigrations` put back.

Three rules the gates keep, in `decode`:

- **The format gate runs first, and so does the format migration.** The
  package's step normalises the envelope the host's step then walks; reversed,
  a host migration is handed a shape this build has already stopped believing
  in. A document out of range on both axes reports the format one, and there is
  a test that says so.
- **A missing `schema` reads as `legacySchemaVersion` (1)**, never as an error.
  Every document written before a host declared an axis has no key, which is all
  of them the first time it does — refusing those would break exactly the files
  the axis exists to carry forward.
- **A null `schemaVersion` is not the same as 1.** It means the host has no
  opinion, so a `schema` key is read, reported on the document and written back
  untouched rather than gated. `encode` prefers `document.schemaVersion` over
  the codec's for that reason, the way it already prefers `document.packageVersion`.

`_packageStamp` duplicates the version in `pubspec.yaml` by hand and nothing
checks it. Bump both together.
