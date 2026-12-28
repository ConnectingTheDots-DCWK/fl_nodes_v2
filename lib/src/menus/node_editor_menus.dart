import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../controller/node_editor_controller.dart';
import '../geometry/connection_path.dart' show RoutePoint;
import '../l10n/node_editor_localizations.dart';
import '../model/graph_node.dart';
import '../model/node_connection.dart';
import '../model/node_group.dart';
import '../model/port_ref.dart';
import 'node_menu_entry.dart';

/// What the app user right-clicked.
@immutable
sealed class NodeMenuTarget {
  const NodeMenuTarget(this.scenePosition);

  /// Where the click landed, in scene coordinates.
  final Offset scenePosition;
}

final class NodeMenuNodeTarget extends NodeMenuTarget {
  const NodeMenuNodeTarget(this.node, super.scenePosition);
  final GraphNode node;
}

final class NodeMenuPortTarget extends NodeMenuTarget {
  const NodeMenuPortTarget(this.port, super.scenePosition);
  final PortRef port;
}

final class NodeMenuConnectionTarget extends NodeMenuTarget {
  const NodeMenuConnectionTarget(
    this.connection,
    super.scenePosition, {
    this.waypoint,
    this.insertion,
  });

  final NodeConnection connection;

  /// The index of the waypoint the click landed on, or null for the wire
  /// itself. A handle is part of its wire rather than a target of its own,
  /// so the menu is the wire's with a line about the handle.
  final int? waypoint;

  /// Where a waypoint added from this menu would go: the nearest point on
  /// the curve as drawn, which only the editor can answer since the curve
  /// depends on the theme. Null when the click was on a handle.
  final RoutePoint? insertion;
}

final class NodeMenuGroupTarget extends NodeMenuTarget {
  const NodeMenuGroupTarget(this.group, super.scenePosition);
  final NodeGroup group;
}

final class NodeMenuCanvasTarget extends NodeMenuTarget {
  const NodeMenuCanvasTarget(super.scenePosition);
}

/// Everything a menu needs that the controller cannot supply on its own.
///
/// The three project actions and [describeNode] are callbacks rather than
/// direct calls because each of them wants a [BuildContext] — a confirmation,
/// a dialog, somewhere to report a failed load. The editor owns those; the
/// entry builders below stay pure, which is what lets them be tested without
/// a widget tree.
@immutable
class NodeMenuRequest {
  const NodeMenuRequest({
    required this.controller,
    required this.target,
    required this.viewportSize,
    required this.describeNode,
    required this.renameGroup,
    required this.newProject,
    required this.openProject,
    required this.saveProject,
    this.localizations = const DefaultNodeEditorLocalizations(),
  });

  final NodeEditorController controller;
  final NodeMenuTarget target;

  /// Needed to centre the view and to zoom about the middle of it.
  final Size viewportSize;

  final void Function(GraphNode node, String description) describeNode;

  /// Asks for a new name for a group. A dialog, so it needs a context.
  final void Function(NodeGroup group) renameGroup;
  final VoidCallback newProject;
  final VoidCallback openProject;
  final VoidCallback saveProject;

  /// The words the default entries are labelled with. The editor fills it
  /// from [NodeEditorLocalizations.of]; on a request built by hand it is
  /// English.
  final NodeEditorLocalizations localizations;

  Offset get scenePosition => target.scenePosition;
}

/// Decides the entries of a menu, given the ones the editor would have shown.
typedef NodeMenuBuilder =
    List<NodeMenuEntry> Function(
      NodeMenuRequest request,
      List<NodeMenuEntry> defaults,
    );

/// The editor's right-click menus.
///
/// Pass `contextMenus: null` to [NodeEditor] to turn them off entirely. A host
/// that supplies its own `onNodeSecondaryTap` or `onCanvasSecondaryTap` keeps
/// it — the callback wins for that target and no built-in menu opens, so
/// nothing that worked before starts showing two things at once.
@immutable
class NodeEditorMenus {
  const NodeEditorMenus({
    this.showProjectMenu = true,
    this.createOnDrop = false,
    this.searchCreate = true,
    this.build,
    this.onError,
  });

  /// Whether the canvas menu offers new / open / save / undo / redo.
  ///
  /// Open and save are individually disabled unless the host has given
  /// `controller.project` a source and a sink, so an app that wires neither
  /// gets undo and redo and nothing that pretends to work.
  final bool showProjectMenu;

  /// Whether dropping a wire on empty canvas offers the "Create" menu there.
  ///
  /// Off by default: a wire let go by accident should cost nothing. When it is
  /// on the menu replaces `NodeEditor.onConnectionDropped`, which is not
  /// called — the two would otherwise both make a node out of one gesture.
  final bool createOnDrop;

  /// Whether the Create menu opens with a field that finds a node type by
  /// name across every category — a [NodeMenuEntry.search] at the head of
  /// the right-click submenu and of the menu a dropped wire opens.
  final bool searchCreate;

  /// Rewrites the entries just before they are shown.
  ///
  /// It receives the defaults, so adding one line is `[...defaults, mine]`
  /// rather than rebuilding the menu. Returning an empty list opens nothing.
  final NodeMenuBuilder? build;

  /// Where a failed open or save goes. Defaults to [FlutterError.reportError].
  final void Function(Object error, StackTrace stackTrace)? onError;

  /// The entries to show, defaults through [build].
  List<NodeMenuEntry> entriesFor(NodeMenuRequest request) {
    final defaults = NodeMenuEntry.tidy(defaultsFor(request));
    final hook = build;
    if (hook == null) return defaults;
    return NodeMenuEntry.tidy(hook(request, defaults));
  }

  /// The entries the editor would show, before [build] gets a say.
  List<NodeMenuEntry> defaultsFor(NodeMenuRequest request) =>
      switch (request.target) {
        NodeMenuNodeTarget(node: final node) => _nodeEntries(request, node),
        NodeMenuPortTarget(port: final port) => _portEntries(request, port),
        NodeMenuConnectionTarget(connection: final connection) =>
          _connectionEntries(request, connection),
        NodeMenuGroupTarget(group: final group) => _groupEntries(
          request,
          group,
        ),
        NodeMenuCanvasTarget() => _canvasEntries(request),
      };

  // ------------------------------------------------------------------ node

  List<NodeMenuEntry> _nodeEntries(NodeMenuRequest request, GraphNode node) {
    final words = request.localizations;
    final controller = request.controller;
    final selection = controller.selection;
    final clipboard = controller.clipboard;
    // Right-clicking selects first, so there is always something under these
    // — but it may be a node its definition keeps from being copied or
    // deleted, and an entry that would do nothing is greyed out instead.
    final canCopy = clipboard.canCopy;
    final canDelete = selection.canDelete;
    final description = controller.definitions[node.type]?.description;

    return <NodeMenuEntry>[
      NodeMenuEntry(
        id: NodeMenuEntryId.cut,
        label: words.cut,
        icon: Icons.content_cut,
        shortcut: const SingleActivator(LogicalKeyboardKey.keyX, control: true),
        onSelected: canCopy ? () => clipboard.cut() : null,
      ),
      NodeMenuEntry(
        id: NodeMenuEntryId.copy,
        label: words.copy,
        icon: Icons.copy_outlined,
        shortcut: const SingleActivator(LogicalKeyboardKey.keyC, control: true),
        onSelected: canCopy ? () => clipboard.copy() : null,
      ),
      NodeMenuEntry(
        id: NodeMenuEntryId.delete,
        label: words.delete,
        icon: Icons.delete_outline,
        shortcut: const SingleActivator(LogicalKeyboardKey.delete),
        onSelected: canDelete ? selection.deleteSelected : null,
      ),
      const NodeMenuEntry.separator(),
      // "Group" for a fresh frame, "Add to group" when one is in the
      // selection — the same command either way, named after what it is about
      // to do. The keystroke is the real path; this is how anyone finds out
      // there is one. Disabled rather than hidden when the selection cannot be
      // framed, so the entry teaches the rule instead of vanishing without
      // saying why.
      NodeMenuEntry(
        id: NodeMenuEntryId.group,
        label: controller.selection.groupIds.isEmpty
            ? words.group
            : words.addToGroup,
        icon: Icons.select_all,
        shortcut: const SingleActivator(LogicalKeyboardKey.keyG, control: true),
        onSelected: _canGroup(controller) ? controller.groupSelection : null,
      ),
      if (description != null && description.trim().isNotEmpty)
        NodeMenuEntry(
          id: NodeMenuEntryId.description,
          label: words.description,
          icon: Icons.info_outline,
          onSelected: () => request.describeNode(node, description),
        ),
    ];
  }

  /// Mirrors the rules in [NodeEditorController.groupSelection]. Asked here so
  /// the entry can be greyed out rather than doing nothing when chosen.
  static bool _canGroup(NodeEditorController controller) {
    final selection = controller.selection;
    if (selection.groupIds.length > 1) return false;
    final target = selection.groupIds.isEmpty ? null : selection.groupIds.first;
    final loose = <String>[
      for (final id in selection.nodeIds)
        if (controller.graph.nodes.containsKey(id)) id,
    ];
    if (loose.isEmpty) return false;
    for (final id in loose) {
      final owner = controller.graph.groupOf(id);
      if (owner != null && owner.id != target) return false;
    }
    return true;
  }

  // ----------------------------------------------------------------- group

  List<NodeMenuEntry> _groupEntries(NodeMenuRequest request, NodeGroup group) {
    final words = request.localizations;
    final controller = request.controller;
    final canCopy = controller.clipboard.canCopy;

    return <NodeMenuEntry>[
      NodeMenuEntry(
        id: NodeMenuEntryId.cut,
        label: words.cut,
        icon: Icons.content_cut,
        shortcut: const SingleActivator(LogicalKeyboardKey.keyX, control: true),
        onSelected: canCopy ? () => controller.clipboard.cut() : null,
      ),
      NodeMenuEntry(
        id: NodeMenuEntryId.copy,
        label: words.copy,
        icon: Icons.copy_outlined,
        shortcut: const SingleActivator(LogicalKeyboardKey.keyC, control: true),
        onSelected: canCopy ? () => controller.clipboard.copy() : null,
      ),
      // Says what it takes with it. Deleting a frame and leaving the nodes is
      // a different command, and it is the next one down.
      NodeMenuEntry(
        id: NodeMenuEntryId.deleteWithContents,
        label: words.deleteWithContents,
        icon: Icons.delete_outline,
        shortcut: const SingleActivator(LogicalKeyboardKey.delete),
        onSelected: controller.selection.canDelete
            ? controller.selection.deleteSelected
            : null,
      ),
      NodeMenuEntry(
        id: NodeMenuEntryId.disband,
        label: words.disband,
        icon: Icons.grid_off_outlined,
        onSelected: () => controller.disbandGroups(<String>[group.id]),
      ),
      const NodeMenuEntry.separator(),
      NodeMenuEntry(
        id: NodeMenuEntryId.rename,
        label: words.rename,
        icon: Icons.edit_outlined,
        onSelected: () => request.renameGroup(group),
      ),
      NodeMenuEntry(
        id: NodeMenuEntryId.colour,
        label: words.colour,
        icon: Icons.palette_outlined,
        children: <NodeMenuEntry>[
          NodeMenuEntry(
            id: NodeMenuEntryId.neutralColour,
            label: words.neutralColour,
            onSelected: () => controller.setGroupColor(group.id, null),
          ),
          for (final swatch in NodeGroup.palette)
            NodeMenuEntry(
              id: NodeMenuEntryId.colourSwatch,
              label: '#${swatch.toARGB32().toRadixString(16).substring(2)}',
              onSelected: () => controller.setGroupColor(group.id, swatch),
            ),
        ],
      ),
    ];
  }

  // ------------------------------------------------------------------ port

  List<NodeMenuEntry> _portEntries(NodeMenuRequest request, PortRef port) {
    final words = request.localizations;
    final controller = request.controller;
    final wires = controller.graph
        .connectionsAt(port)
        .map((connection) => connection.id)
        .toList(growable: false);

    return <NodeMenuEntry>[
      NodeMenuEntry(
        id: NodeMenuEntryId.cutLinks,
        label: words.cutLinks(wires.length),
        icon: Icons.link_off,
        onSelected: wires.isEmpty
            ? null
            : () => controller.removeConnections(wires),
      ),
    ];
  }

  // ------------------------------------------------------------------ link

  List<NodeMenuEntry> _connectionEntries(
    NodeMenuRequest request,
    NodeConnection connection,
  ) {
    final controller = request.controller;
    final words = request.localizations;

    void goTo(String nodeId) {
      controller.selection.selectNode(nodeId);
      controller.camera.centerOnNode(nodeId, request.viewportSize);
    }

    // A self-connection leaves nowhere to go, and both ends would scroll to
    // the same place.
    final loops = connection.from.nodeId == connection.to.nodeId;

    final target = request.target as NodeMenuConnectionTarget;
    final waypoint = target.waypoint;
    final insertion = target.insertion;

    return <NodeMenuEntry>[
      NodeMenuEntry(
        id: NodeMenuEntryId.goToSource,
        label: words.goToSource,
        icon: Icons.arrow_back,
        onSelected: loops ? null : () => goTo(connection.from.nodeId),
      ),
      NodeMenuEntry(
        id: NodeMenuEntryId.goToDestination,
        label: words.goToDestination,
        icon: Icons.arrow_forward,
        onSelected: loops ? null : () => goTo(connection.to.nodeId),
      ),
      const NodeMenuEntry.separator(),
      // On a handle the line is about that handle; on the wire it is about
      // the place clicked. Either way the third line clears the route.
      if (waypoint != null)
        NodeMenuEntry(
          id: NodeMenuEntryId.removeWaypoint,
          label: words.removeWaypoint,
          icon: Icons.remove_circle_outline,
          onSelected: () => controller.removeWaypoint(connection.id, waypoint),
        )
      else
        NodeMenuEntry(
          id: NodeMenuEntryId.addWaypointHere,
          label: words.addWaypointHere,
          icon: Icons.add_circle_outline,
          onSelected: insertion == null
              ? null
              : () => controller.insertWaypoint(
                  connection.id,
                  insertion.index,
                  insertion.position,
                ),
        ),
      NodeMenuEntry(
        id: NodeMenuEntryId.clearWaypoints,
        label: words.clearWaypoints,
        icon: Icons.linear_scale,
        onSelected: connection.waypoints.isEmpty
            ? null
            : () => controller.setConnectionWaypoints(
                connection.id,
                const <Offset>[],
              ),
      ),
      const NodeMenuEntry.separator(),
      NodeMenuEntry(
        id: NodeMenuEntryId.deleteLink,
        label: words.delete,
        icon: Icons.delete_outline,
        onSelected: () => controller.removeConnections(<String>[connection.id]),
      ),
    ];
  }

  // ---------------------------------------------------------------- canvas

  List<NodeMenuEntry> _canvasEntries(NodeMenuRequest request) {
    final words = request.localizations;
    final controller = request.controller;
    final camera = controller.camera;
    final size = request.viewportSize;
    final create = _createEntries(request);

    return <NodeMenuEntry>[
      NodeMenuEntry(
        id: NodeMenuEntryId.centerView,
        label: words.centerView,
        icon: Icons.center_focus_weak_outlined,
        onSelected: controller.graph.isEmpty
            ? null
            : () => camera.centerOnContent(size),
      ),
      NodeMenuEntry(
        id: NodeMenuEntryId.resetZoom,
        label: words.resetZoom,
        icon: Icons.youtube_searched_for,
        // About the middle of the viewport, so whatever the user was looking
        // at is still what they are looking at.
        onSelected: () => camera.setScale(
          1,
          focalScreenPoint: Offset(size.width / 2, size.height / 2),
        ),
      ),
      NodeMenuEntry(
        id: NodeMenuEntryId.paste,
        label: words.paste,
        icon: Icons.paste_outlined,
        shortcut: const SingleActivator(LogicalKeyboardKey.keyV, control: true),
        onSelected: controller.clipboard.canPaste
            ? () => controller.clipboard.paste(
                scenePosition: request.scenePosition,
              )
            : null,
      ),
      const NodeMenuEntry.separator(),
      // Nothing to create is not the same as an empty submenu to open: a host
      // that has named none of its definitions gets no Create at all.
      if (create.isNotEmpty)
        NodeMenuEntry(
          id: NodeMenuEntryId.create,
          label: words.create,
          icon: Icons.add,
          children: _searchable(request, create),
        ),
      // Its own entry rather than one more line inside Create, so a host that
      // does not want notes can drop it from `build` with a `where` instead of
      // rebuilding the submenu around it.
      NodeMenuEntry(
        id: NodeMenuEntryId.addComment,
        label: words.addComment,
        icon: Icons.sticky_note_2_outlined,
        onSelected: () => controller.selection.selectNode(
          controller.addComment(position: request.scenePosition),
        ),
      ),
      if (showProjectMenu)
        NodeMenuEntry(
          id: NodeMenuEntryId.project,
          label: words.project,
          icon: Icons.folder_outlined,
          children: _projectEntries(request),
        ),
    ];
  }

  /// The "Create" entries alone, with a custom action per node type.
  ///
  /// The drop-to-create path shows the same list but has to wire the new node
  /// up afterwards, and that is the only difference between the two.
  ///
  /// Headed by the search field when [searchCreate] is on.
  List<NodeMenuEntry> createEntriesFor(
    NodeMenuRequest request,
    void Function(String type) onCreate,
  ) => _searchable(request, _createEntries(request, onCreate));

  List<NodeMenuEntry> _searchable(
    NodeMenuRequest request,
    List<NodeMenuEntry> create,
  ) => searchCreate && create.isNotEmpty
      ? <NodeMenuEntry>[
          NodeMenuEntry.search(label: request.localizations.searchNodes),
          ...create,
        ]
      : create;

  /// One entry per definition that has been given a [NodeDefinition.label],
  /// grouped by category when any of them names one.
  List<NodeMenuEntry> _createEntries(
    NodeMenuRequest request, [
    void Function(String type)? onCreate,
  ]) {
    final controller = request.controller;
    final registry = controller.definitions;

    final creatable = <String>[
      for (final type in registry.types)
        if (registry[type]?.label != null) type,
    ]..sort((a, b) => registry[a]!.label!.compareTo(registry[b]!.label!));

    NodeMenuEntry entryFor(String type) {
      final definition = registry[type]!;
      return NodeMenuEntry(
        label: definition.label!,
        icon: definition.icon,
        onSelected: onCreate == null
            ? () => createNode(request, type)
            : () => onCreate(type),
      );
    }

    final grouped = creatable.any((type) => registry[type]!.category != null);
    if (!grouped) {
      return <NodeMenuEntry>[for (final type in creatable) entryFor(type)];
    }

    // Ungrouped definitions sit at the top, above the named groups, rather
    // than under an invented "Other" heading nobody chose.
    final categories = <String, List<NodeMenuEntry>>{};
    final loose = <NodeMenuEntry>[];
    for (final type in creatable) {
      final category = registry[type]!.category;
      if (category == null) {
        loose.add(entryFor(type));
      } else {
        (categories[category] ??= <NodeMenuEntry>[]).add(entryFor(type));
      }
    }

    final names = categories.keys.toList()..sort();
    return <NodeMenuEntry>[
      ...loose,
      for (final name in names)
        NodeMenuEntry(label: name, children: categories[name]!),
    ];
  }

  List<NodeMenuEntry> _projectEntries(NodeMenuRequest request) {
    final words = request.localizations;
    final controller = request.controller;
    final history = controller.history;
    final project = controller.project;

    return <NodeMenuEntry>[
      NodeMenuEntry(
        id: NodeMenuEntryId.undo,
        label: words.undo,
        icon: Icons.undo,
        shortcut: const SingleActivator(LogicalKeyboardKey.keyZ, control: true),
        onSelected: history.canUndo ? history.undo : null,
      ),
      NodeMenuEntry(
        id: NodeMenuEntryId.redo,
        label: words.redo,
        icon: Icons.redo,
        shortcut: const SingleActivator(
          LogicalKeyboardKey.keyZ,
          control: true,
          shift: true,
        ),
        onSelected: history.canRedo ? history.redo : null,
      ),
      const NodeMenuEntry.separator(),
      NodeMenuEntry(
        id: NodeMenuEntryId.open,
        label: words.open,
        icon: Icons.folder_open_outlined,
        onSelected: project.canLoad ? request.openProject : null,
      ),
      NodeMenuEntry(
        id: NodeMenuEntryId.save,
        label: words.save,
        icon: Icons.save_outlined,
        onSelected: project.canSave ? request.saveProject : null,
      ),
      NodeMenuEntry(
        id: NodeMenuEntryId.newProject,
        label: words.newProject,
        icon: Icons.note_add_outlined,
        onSelected: request.newProject,
      ),
    ];
  }

  /// Adds a node of [type] where the menu was opened and selects it.
  ///
  /// Public because the drop-to-create path builds the same entries and has to
  /// wire the new node up afterwards.
  static String createNode(NodeMenuRequest request, String type) {
    final controller = request.controller;
    final id = controller.nextId(type);
    controller.addNode(
      controller.definitions.instantiate(
        type,
        id: id,
        position: request.scenePosition,
      ),
    );
    controller.selection.selectNode(id);
    return id;
  }
}
