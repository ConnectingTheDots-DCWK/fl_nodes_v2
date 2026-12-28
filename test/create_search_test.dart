import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fl_nodes_v2/fl_nodes_v2.dart';
import 'package:fl_nodes_v2/src/menus/node_editor_menu_host.dart'
    show MenuSearchField;

/// The Create menu finds a node type by name, across its categories, so a
/// host with many does not make the user remember where each one is filed.
void main() {
  final definitions = NodeDefinitionRegistry(const <NodeDefinition>[
    NodeDefinition(
      type: 'step',
      label: 'Step',
      ports: <PortFamily>[
        StaticPortFamily(
          id: 'io',
          ports: <NodePort>[
            NodePort.input(id: 'in'),
            NodePort.output(id: 'out'),
          ],
        ),
      ],
    ),
    NodeDefinition(
      type: 'split',
      label: 'Split path',
      category: 'Flow',
      ports: <PortFamily>[
        StaticPortFamily(
          id: 'io',
          ports: <NodePort>[NodePort.input(id: 'in')],
        ),
      ],
    ),
    NodeDefinition(type: 'text', label: 'Text', category: 'Data'),
  ]);

  group('what a query finds', () {
    NodeMenuEntry leaf(String label, {bool enabled = true}) =>
        NodeMenuEntry(label: label, onSelected: enabled ? () {} : null);
    final entries = <NodeMenuEntry>[
      leaf('Merge paths'),
      const NodeMenuEntry.separator(),
      NodeMenuEntry(
        label: 'Flow',
        children: <NodeMenuEntry>[
          leaf('Split path'),
          leaf('Path off', enabled: false),
        ],
      ),
      NodeMenuEntry(
        label: 'Deep',
        children: <NodeMenuEntry>[
          NodeMenuEntry(
            label: 'Deeper',
            children: <NodeMenuEntry>[leaf('Pathfinder')],
          ),
        ],
      ),
    ];
    List<String> found(String query) => <String>[
      for (final entry in MenuSearchField.matches(entries, query)) entry.label,
    ];

    test('every enabled leaf, however deep, flat; a name starting with the '
        'query first, then menu order', () {
      expect(found('PATH'), <String>[
        'Pathfinder',
        'Merge paths',
        'Split path',
      ]);
    });

    test('every word typed has to be in the name, in any order', () {
      expect(found('path split'), <String>['Split path']);
      expect(found('path zzz'), isEmpty);
    });

    test('nothing typed is the menu as it was', () {
      expect(MenuSearchField.matches(entries, '  '), same(entries));
    });
  });

  Future<NodeEditorController> boot(
    WidgetTester tester, {
    NodeEditorMenus menus = const NodeEditorMenus(createOnDrop: true),
  }) async {
    final controller = NodeEditorController(
      graph: NodeGraph(
        nodes: <GraphNode>[
          GraphNode(
            id: 'a',
            type: 'step',
            position: const Offset(100, 100),
            width: 160,
            height: 90,
          ),
        ],
      ),
      definitions: definitions,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NodeEditor(
            controller: controller,
            theme: NodeEditorTheme.dark(),
            contextMenus: menus,
            nodeBuilder: (_, _, _) =>
                const ColoredBox(color: Color(0xFF2A2E38)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  Offset screenPoint(
    WidgetTester tester,
    NodeEditorController controller,
    Offset scene,
  ) =>
      tester.getTopLeft(find.byType(NodeEditor)) +
      controller.camera.viewport.toScreen(scene);

  bool fieldFocused(WidgetTester tester) => tester
      .widget<EditableText>(find.byType(EditableText))
      .focusNode
      .hasPrimaryFocus;

  Future<void> dropWire(WidgetTester tester, NodeEditorController c) async {
    final from = screenPoint(
      tester,
      c,
      c.layout.portPosition(const PortRef('a', 'out'))!,
    );
    final to = screenPoint(tester, c, const Offset(420, 400));
    final gesture = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 16));
    for (var step = 1; step <= 4; step++) {
      await gesture.moveTo(Offset.lerp(from, to, step / 4)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('a dropped wire\'s menu is typed into at once, and Enter makes '
      'the first match wired up', (tester) async {
    final controller = await boot(tester);
    await dropWire(tester, controller);

    expect(
      fieldFocused(tester),
      isTrue,
      reason: 'the field takes focus as the menu opens',
    );
    await tester.enterText(find.byType(TextField), 'split');
    await tester.pumpAndSettle();
    expect(find.text('Split path'), findsOneWidget, reason: 'out of Flow');
    expect(find.text('Step'), findsNothing);

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final made = controller.graph.nodes.values.where((n) => n.type == 'split');
    expect(made, hasLength(1));
    expect(
      controller.graph.connections.values.single.to.nodeId,
      made.single.id,
    );
    expect(find.byType(TextField), findsNothing, reason: 'the menu closed');
  });

  testWidgets('Down leaves the field for the first match', (tester) async {
    final controller = await boot(tester);
    await dropWire(tester, controller);
    await tester.enterText(find.byType(TextField), 't');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      controller.graph.nodes.values.map((n) => n.type),
      contains('text'),
      reason: '"Text" starts with the query, so it is first',
    );
  });

  testWidgets('a query nobody answers says so', (tester) async {
    final controller = await boot(tester);
    await dropWire(tester, controller);
    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('No match'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(controller.graph.nodes, hasLength(1));
  });

  testWidgets('the right-click Create submenu is headed by the field, which '
      'waits to be reached', (tester) async {
    final controller = await boot(tester, menus: const NodeEditorMenus());
    final gesture = await tester.startGesture(
      screenPoint(tester, controller, const Offset(500, 450)),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    await tester.pumpAndSettle();
    // A mouse, as a user has: hovering the row is what puts focus on it, and
    // a touch tap would leave it on the root's first entry instead.
    final mouse = gesture;
    await mouse.moveTo(
      tester.getCenter(find.text('Create')) + const Offset(4, 0),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsOneWidget);
    expect(fieldFocused(tester), isFalse);
    final field = tester.getCenter(find.byType(TextField));
    await mouse.moveTo(field);
    await tester.pumpAndSettle();
    await mouse.down(field);
    await mouse.up();
    await tester.pumpAndSettle();
    expect(fieldFocused(tester), isTrue, reason: 'clicked into, it types');
    await tester.enterText(find.byType(TextField), 'text');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText))
          .controller
          .selection,
      const TextSelection.collapsed(offset: 3),
      reason: 'Left moves the caret rather than walking out of the submenu',
    );
    await tester.tap(find.text('Text'));
    await tester.pumpAndSettle();
    expect(controller.graph.nodes.values.map((n) => n.type), contains('text'));
  });

  testWidgets('a touch can tap Create and then the field', (tester) async {
    final controller = await boot(tester, menus: const NodeEditorMenus());
    final press = await tester.startGesture(
      screenPoint(tester, controller, const Offset(500, 450)),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 16));
    await press.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget, reason: 'still open');
    expect(fieldFocused(tester), isTrue);
  });

  test('searchCreate off leaves the field out', () {
    final controller = NodeEditorController(definitions: definitions);
    addTearDown(controller.dispose);
    final request = NodeMenuRequest(
      controller: controller,
      target: const NodeMenuCanvasTarget(Offset.zero),
      viewportSize: const Size(800, 600),
      describeNode: (_, _) {},
      renameGroup: (_) {},
      newProject: () {},
      openProject: () {},
      saveProject: () {},
    );
    bool headed(NodeEditorMenus menus) =>
        menus.createEntriesFor(request, (_) {}).first.isSearch;
    expect(headed(const NodeEditorMenus()), isTrue);
    expect(headed(const NodeEditorMenus(searchCreate: false)), isFalse);
  });
}
