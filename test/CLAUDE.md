# Tests

What `test/` and the example's tests have to know about the test harness. Root: `CLAUDE.md`.

## Testing notes

- `testWidgets` **enables semantics by default** (`semanticsEnabled: true`); an
  app does not. This inflated one measurement by 10x. Both benchmarks pass
  `semanticsEnabled: false` with a comment saying why.
- `flutter test` **never rasterises**, so a widget benchmark can only price the
  UI thread. `example/lib/bench.dart` uses `FrameTiming` against a real window
  for the other half.
- `tester.startGesture` defaults to `PointerDeviceKind.touch`, and a touch drag
  always pans by design — a mouse-button test must pass
  `kind: PointerDeviceKind.mouse` or it is testing nothing.
- A point exactly on a node's right edge is *outside* its box; `size.contains`
  is exclusive. Press a few pixels inside.
