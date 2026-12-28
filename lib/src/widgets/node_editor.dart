import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FragmentShader;

import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, Ticker;
import 'package:flutter/services.dart';

import '../controller/node_editor_controller.dart';
import '../geometry/connection_path.dart';
import '../geometry/grid_snap.dart';
import '../geometry/viewport_transform.dart';
import '../model/graph_node.dart';
import '../model/node_port.dart';
import '../model/node_comment.dart';
import '../model/node_connection.dart';
import '../model/node_group.dart';
import '../model/port_ref.dart';
import '../painting/connection_appearance.dart';
import '../painting/connection_label.dart';
import '../painting/connection_layout.dart';
import '../painting/connections_painter.dart';
import '../painting/emphasis_painter.dart';
import '../painting/grid_painter.dart';
import '../painting/grid_shader.dart';
import '../painting/node_sketch.dart';
import '../painting/overlay_painter.dart';
import '../painting/port_appearance.dart';
import '../painting/ports_painter.dart';
import '../painting/sketch_cache.dart';
import '../painting/sketch_painter.dart';
import '../l10n/node_editor_localizations.dart';
import '../menus/node_editor_menu_host.dart';
import '../menus/node_editor_menus.dart';
import '../minimap/minimap_config.dart';
import '../minimap/minimap_controller.dart';
import '../minimap/minimap_panel.dart';
import 'node_description_dialog.dart';
import '../theme/node_editor_theme.dart';
import 'comment_view.dart';
import 'connection_label_editor.dart';
import 'edge_scroll_config.dart';
import 'group_name_editor.dart';
import 'group_view.dart';
import 'node_editor_scope.dart';
import 'node_view.dart';

/// Whether a scroll pans the canvas instead of zooming it, in place of
/// `kIsWeb`, which a test cannot change. Null means "whatever the platform
/// says".
@visibleForTesting
bool? debugWheelPansOverride;

/// What a primary-button drag on empty canvas does.
///
/// Either way the view can always be panned with the middle button, with
/// space held, with a trackpad, or with a touch drag — navigation gestures are
/// never taken over by selection.
enum CanvasDragBehavior {
  /// Drag sweeps a selection rectangle, the way a desktop file manager does.
  /// Hold shift or control to add to the existing selection.
  marquee,

  /// Drag moves the view. Hold shift to sweep a selection rectangle instead.
  pan,
}

/// An interactive, pannable and zoomable node graph canvas.
///
/// The widget owns interaction only: geometry comes from the model, state from
/// the [controller], and node bodies from [nodeBuilder]. Swapping the builder
/// is enough to retarget the editor at a different domain.
///
/// ```dart
/// NodeEditor(
///   controller: controller,
///   nodeBuilder: (context, node, state) => MyCard(node: node, state: state),
/// )
/// ```
class NodeEditor extends StatefulWidget {
  const NodeEditor({
    super.key,
    required this.controller,
    required this.nodeBuilder,
    this.theme,
    this.canvasDragBehavior = CanvasDragBehavior.marquee,
    this.enableKeyboardShortcuts = true,
    this.autofocus = true,
    this.zoomSensitivity = 0.0022,
    this.onNodeTap,
    this.onNodeDoubleTap,
    this.onNodeSecondaryTap,
    this.onConnectionTap,
    this.onConnectionCreated,
    this.onConnectionDropped,
    this.onEditConnectionLabel,
    this.onCanvasTap,
    this.onCanvasSecondaryTap,
    this.onPortSecondaryTap,
    this.portTooltip,
    this.portAppearance,
    this.connectionAppearance,
    this.connectionAppearanceRepaint,
    this.descriptionBuilder,
    this.onConnectionSecondaryTap,
    this.contextMenus = const NodeEditorMenus(),
    this.edgeScroll = const EdgeScrollConfig(),
    this.minimap,
    this.minimapController,
    this.sketches,
  });

  final NodeEditorController controller;

  /// Builds the body of each node.
  final NodeWidgetBuilder nodeBuilder;

  /// Defaults to [NodeEditorTheme.dark] or [NodeEditorTheme.light] based on
  /// the ambient [Theme] brightness.
  final NodeEditorTheme? theme;

  final CanvasDragBehavior canvasDragBehavior;

  /// Delete, undo/redo, select-all, escape and arrow-key nudging.
  final bool enableKeyboardShortcuts;

  final bool autofocus;

  /// Zoom applied per logical pixel of scroll wheel travel.
  final double zoomSensitivity;

  final void Function(GraphNode node)? onNodeTap;
  final void Function(GraphNode node)? onNodeDoubleTap;
  final void Function(GraphNode node, Offset globalPosition)?
  onNodeSecondaryTap;
  final void Function(NodeConnection connection)? onConnectionTap;
  final void Function(NodeConnection connection)? onConnectionCreated;

  /// A connection drag released over empty canvas — the usual hook for a
  /// "create a node here" affordance.
  final void Function(PortRef source, Offset scenePosition)?
  onConnectionDropped;

  /// Asked for a new caption when the app user taps a captionable link.
  ///
  /// Only links whose [LinkDefinition] opts in are tappable this way. Return the
  /// new caption, an empty string to clear it, or null to leave it alone.
  /// Defaults to [showConnectionLabelEditor].
  final Future<String?> Function(
    BuildContext context,
    NodeConnection connection,
  )?
  onEditConnectionLabel;

  final void Function(Offset scenePosition)? onCanvasTap;
  final void Function(Offset scenePosition, Offset globalPosition)?
  onCanvasSecondaryTap;

  final void Function(PortRef port, Offset globalPosition)? onPortSecondaryTap;

  /// What to say about a port the pointer has come to rest on, or null for
  /// nothing.
  ///
  /// **The package cannot write this sentence itself**, which is the whole
  /// reason it is a callback. A port's `dataType` is a tag the *host* chose —
  /// `numberList`, `assetList` — and printing it raw would show an author a
  /// spelling that appears nowhere else in their application. The host knows
  /// what its own tags are called out loud; this asks it.
  ///
  /// Returning null or an empty string for a port shows nothing for that one,
  /// so a host can label the ports worth labelling and leave the obvious ones
  /// alone.
  final String? Function(GraphNode node, NodePort port)? portTooltip;

  /// How a port's handle is drawn, or null for the theme's look for its
  /// kind — [NodeEditorTheme.controlPortShape] or
  /// [NodeEditorTheme.dataPortShape], at [NodeEditorTheme.portRadius] in the
  /// port's own colour.
  ///
  /// For the ports a host wants told apart from others of their kind, where
  /// the kind cannot do it: a wire joins two ports of one kind, so a data
  /// input that takes several wires has to stay a data port and look like
  /// something else. The usual answer reads the port's limit, or the node's
  /// type:
  ///
  /// ```dart
  /// portAppearance: (node, port) => switch (node.type) {
  ///   'joint' => PortAppearance.hidden, // the body is the dot
  ///   _ when port.isInput && port.maxConnections != 1 =>
  ///     const PortAppearance(shape: PortShape.pill),
  ///   _ => null,
  /// },
  /// ```
  ///
  /// Asked at paint time, so the answer may follow from the graph — a limit
  /// the host derives from what is wired — and is never stored in the
  /// document. It decides only what is drawn: picking stays a radius about
  /// the anchor, so every handle is grabbed the same way, a hidden one
  /// included.
  ///
  /// It is called for every handle on screen on every repaint, panning
  /// included, so keep it to a lookup. Pass the same function each build — a
  /// new closure repaints the handles, though it rebuilds nothing.
  final PortAppearanceResolver? portAppearance;

  /// How each wire is drawn — its colour, width and dash — or null for the
  /// theme's.
  ///
  /// Asked at paint time, so the answer is presentation and never part of the
  /// document: nothing is stored, nothing reaches the history, and a wire
  /// takes the colour of a port whose colour moved through
  /// [NodeEditorController.revalidate] the moment it repaints. The usual use
  /// is a wire the colour of the type it carries:
  ///
  /// ```dart
  /// connectionAppearance: (connection, from, to) =>
  ///     ConnectionAppearance(color: from.color),
  /// ```
  ///
  /// A connection's own `color` applies where the answer gives none. Hover,
  /// selection and a focus still colour a wire the theme's way, and the
  /// minimap ignores this: it is a panorama, not a second canvas.
  ///
  /// It is called for every wire on screen on every repaint, panning
  /// included, so keep it to a lookup. Pass the same function each build — a
  /// new closure repaints the wires, though it rebuilds nothing.
  final ConnectionAppearanceResolver? connectionAppearance;

  /// Repaints the wires whenever it notifies, so [connectionAppearance] can
  /// read state the host keeps outside the graph — a node that is running, a
  /// branch nothing reaches — and be asked again when that state moves.
  ///
  /// The wires already repaint for every edit, hover and selection change;
  /// this is for everything else. It repaints and rebuilds nothing, so it may
  /// notify as often as the state changes. Null, the default, adds no
  /// trigger.
  final Listenable? connectionAppearanceRepaint;

  /// Renders a node's description in the "About this node" dialog, or null to
  /// show it as plain selectable text.
  ///
  /// **The package will not decide what a description is written in.**
  /// [NodeDefinition.description] is a string, and whether it is prose, Markdown
  /// or something a host invented is the host's business — a package that
  /// rendered Markdown would be a package that depends on a Markdown renderer,
  /// which is a dependency every consumer pays for one dialog. So the default
  /// stays [SelectableText] and a host that writes Markdown passes its own
  /// body here, with its own styles, its own link handling and its own
  /// extensions already in it.
  final Widget Function(BuildContext context, String description)?
  descriptionBuilder;
  final void Function(NodeConnection connection, Offset globalPosition)?
  onConnectionSecondaryTap;

  /// The right-click menus, or null for none.
  ///
  /// Supplying one of the `onSecondaryTap` callbacks above takes that target
  /// over: the callback is called and no built-in menu opens for it, so a host
  /// that already had its own menu keeps it and does not get two.
  final NodeEditorMenus? contextMenus;

  /// Scrolling the canvas by holding a drag against its edge, or null for
  /// none.
  ///
  /// On by default, like [contextMenus]: a wire dragged toward a node that is
  /// off screen has nowhere to go otherwise but a zoom-out first. It follows a
  /// wire, a node, a group and the marquee; the corner grip is not scrolled.
  final EdgeScrollConfig? edgeScroll;

  /// The minimap panel, or null for none.
  ///
  /// Off by default, unlike [contextMenus]: a right-click already means a
  /// menu, where a panel sitting over the canvas is a thing a host has to ask
  /// for. `minimap: const MinimapConfig()` is the whole opt-in.
  final MinimapConfig? minimap;

  /// Where the panel's own state lives — its placement, its size, whether it
  /// is folded, and what it draws.
  ///
  /// The editor makes one when this is null. Supply one to persist the
  /// placement across sessions, or to drive the panel from elsewhere; a
  /// supplied controller is the host's to dispose.
  final MinimapController? minimapController;

  /// Level of detail, or null to build every node as a widget at every zoom.
  ///
  /// Off by default, like [minimap]: zoomed out past [NodeSketches.below],
  /// each node is drawn from the sketch the host describes instead of being
  /// built, and a host has to say what its nodes look like for that to mean
  /// anything. A node being dragged or resized, or holding the keyboard
  /// focus, stays built whatever the zoom.
  final NodeSketches? sketches;

  @override
  State<NodeEditor> createState() => NodeEditorState();
}

/// What the current press on the canvas turned out to mean.
///
/// [node] is a press on a sketched node, which has no widget of its own to
/// catch it: the canvas moves the selection on the node's behalf.
///
/// [blocked] is a press that must not become a drag at all — a secondary
/// press, which opens a menu instead. It needs its own state rather than
/// simply staying [none], because [none] falls through to panning.
enum _CanvasGesture { none, pan, marquee, port, waypoint, node, blocked }

class NodeEditorState extends State<NodeEditor>
    with SingleTickerProviderStateMixin {
  final GlobalKey _canvasKey = GlobalKey();
  final FocusNode _focusNode = FocusNode(debugLabel: 'NodeEditor');
  final MenuController _menuController = MenuController();
  final GlobalKey<NodeEditorMenuHostState> _menuHostKey =
      GlobalKey<NodeEditorMenuHostState>();

  /// Draws the comment notes, in place of the host's `nodeBuilder`.
  ///
  /// Torn off once and held, because [_NodeSlot] compares builders by
  /// identity and a tear-off is not guaranteed identical to the last one. Read
  /// per build, it would look like a new builder every frame and hand back the
  /// rebuild isolation the slot exists for.
  late final NodeWidgetBuilder _commentBuilder = _buildComment;

  Widget _buildComment(
    BuildContext context,
    GraphNode node,
    NodeRenderState _,
  ) => CommentView(node: node, controller: _controller);

  /// Held for the same reason [_commentBuilder] is: [_MinimapSlot] compares
  /// its inputs by identity, and a closure built per frame is the one input
  /// that can never compare equal to the last one.
  late final VoidCallback _requestCanvasFocus = _focusNode.requestFocus;

  /// Made only when the host supplies none, and disposed only if made here.
  MinimapController? _ownedMinimap;

  MinimapController get _minimap =>
      widget.minimapController ?? (_ownedMinimap ??= MinimapController());

  final _MinimapSlot _minimapSlot = _MinimapSlot();

  /// Where the minimap panel currently is, in canvas-local coordinates.
  ///
  /// Reported by the panel rather than recomputed here, because resolving it
  /// means knowing the config's alignment and the clamp — and two copies of
  /// that arithmetic is how a guard stops guarding.
  Rect? _minimapRect;

  void _setMinimapRect(Rect rect) => _minimapRect = rect;

  /// True where a pointer at [localPosition] is over the minimap.
  ///
  /// [MouseRegion.opaque] and [HitTestBehavior.opaque] stop *siblings lower in
  /// the stack*; they do not stop **ancestors**, and every annotation along
  /// the hit-test path still gets its callback. The [Listener] and
  /// [MouseRegion] wrapping this canvas are both ancestors of the panel, so
  /// the panel cannot shadow them and the editor has to ask.
  bool _overMinimap(Offset localPosition) =>
      widget.minimap != null &&
      (_minimapRect?.contains(localPosition) ?? false);

  NodeEditorTheme? _resolvedTheme;

  /// Null until the grid shader compiles, and permanently null where fragment
  /// shaders are unavailable; the painter falls back to CPU lines either way.
  FragmentShader? _gridShader;

  // Canvas gesture state.
  _CanvasGesture _canvasGesture = _CanvasGesture.none;
  Offset _lastFocalPoint = Offset.zero;
  double _gestureStartScale = 1;
  int _pointerButtons = 0;
  Offset? _marqueeAnchor;
  Rect? _marquee;
  bool _marqueeAdditive = false;

  /// Selection the marquee started from, so an additive sweep adds to it
  /// instead of replacing it on the first frame.
  Set<String> _marqueeBase = const <String>{};

  /// Screen-space travel before a press is treated as a sweep rather than a
  /// click. Without it, every click on the canvas would run a zero-area
  /// selection and fight with the tap handler.
  static const double _marqueeSlop = 3;

  PointerDeviceKind? _pointerKind;

  /// Where the pointer actually went down.
  ///
  /// A scale gesture reports its start where it *won the arena*, which is a
  /// touch slop away from the press once a tap recogniser has competed for it.
  /// Anchoring the rubber band there would leave it visibly detached from the
  /// point the user clicked.
  Offset? _pointerDownPosition;

  // Two-finger touch state: every touch on the canvas by pointer, local.
  final Map<int, Offset> _touches = <int, Offset>{};
  // True from the second finger landing until the last one lifts.
  bool _touchNavigating = false;
  // The pinch baseline: the camera, and the two fingers' midpoint and spread.
  ({ViewportTransform viewport, Offset centroid, double span})? _pinch;

  // Trackpad pan/zoom state.
  ViewportTransform _panZoomStart = ViewportTransform.identity;
  Offset _panZoomLastPan = Offset.zero;

  // Node drag state.
  Set<String> _draggingNodeIds = const <String>{};

  /// Where the drag began, in **scene** space.
  ///
  /// Scene rather than screen so the delta is `toScene(pointer) - origin`,
  /// which is what makes the edge scroll work at all: the camera moves under
  /// a pointer that has not, the same screen point now names a different
  /// scene point, and the nodes follow it. A screen-space delta would have
  /// had to be told how far the camera had gone. It also puts a wheel-zoom
  /// mid-drag right for free, since a zoom about the pointer leaves the scene
  /// point under it where it was.
  Offset? _nodeDragOrigin;
  Map<String, Offset> _nodeDragStartPositions = const <String, Offset>{};

  // Edge scroll state.

  /// Pans the camera while a drag is parked against an edge.
  ///
  /// A [Ticker] rather than a periodic timer: it is muted with the widget's
  /// [TickerMode], it stops with the frame clock in tests, and its elapsed
  /// time makes the speed a per-second figure rather than a per-frame one.
  late final Ticker _edgeScrollTicker;
  Offset _edgeScrollVelocity = Offset.zero;
  Duration _edgeScrollElapsed = Duration.zero;

  /// The last position a wire or node drag was seen at, in canvas-local
  /// coordinates; where the drag is re-applied after each scroll step.
  Offset? _dragPointer;

  // Connection drag state.
  PortRef? _pendingSource;
  PortRef? _pendingTarget;
  PendingConnection? _pending;

  String? _hoveredConnectionId;
  PortRef? _hoveredPort;
  WaypointRef? _hoveredWaypoint;

  /// The handle being dragged along its wire, for the length of the press.
  WaypointRef? _draggingWaypoint;

  /// The last primary tap on the canvas, for the double tap the canvas
  /// synthesises itself — see [_handleCanvasTapUp].
  ({DateTime at, Offset local})? _lastCanvasTap;

  Size _viewportSize = Size.zero;

  /// One [_NodeSlot] per node currently on screen, holding its widget and its
  /// callbacks so both survive a rebuild of the canvas around them.
  final Map<String, _NodeSlot> _slots = <String, _NodeSlot>{};
  int _slotGeneration = 0;

  Map<String, Set<String>> _connectedPortsCache = const <String, Set<String>>{};
  Map<String, NodeConnection>? _connectedPortsSource;

  /// Scene-space connection paths, rebuilt only when the graph moves.
  final ConnectionLayout _connections = ConnectionLayout();

  /// Every node's sketch, laid out once and kept until it could be stale.
  final SketchCache _sketches = SketchCache();

  /// Whether the zoom is past [NodeSketches.below], with the hysteresis that
  /// stops a zoom settling on the line from flickering between the two.
  bool _sketching = false;

  /// The listenable [NodeSketches.refresh] is subscribed through.
  Listenable? _sketchRefresh;

  /// The notes' sketch, held per canvas colour for the reason
  /// [_commentBuilder] is held: the cache compares sketchers by identity.
  NodeSketcher? _commentSketcher;
  Color? _commentSketcherBackground;

  /// Either side of [NodeSketches.below], in zoom, before the switch is made.
  static const double _sketchHysteresis = 0.03;

  /// How long a frame may spend laying out sketches. Laying one out is the
  /// engine's text layout — about a tenth of a millisecond for a card with a
  /// paragraph on it — so a screenful at once is a visible stall, and this
  /// spreads it over frames. A node whose sketch is not ready stays built.
  static const Duration _sketchBudget = Duration(milliseconds: 4);

  /// How far above [NodeSketches.below] sketches start being laid out
  /// ahead of the switch, as a multiple of it: a zoom heading out has its
  /// sketches ready by the time it gets there.
  static const double _sketchPrewarm = 1.6;

  bool _sketchFramePending = false;

  /// Whether this controller's nodes have been built once: the first build
  /// is built whole, since there is nothing on screen yet to stand in.
  bool _nodesMounted = false;

  NodeEditorController get _controller => widget.controller;
  ViewportTransform get _viewport => _controller.camera.viewport;
  NodeEditorTheme get _theme => _resolvedTheme!;

  /// Screen-space picking slop converted to scene units, so the target stays
  /// the same physical size at any zoom.
  double get _connectionTolerance =>
      _theme.connectionHitTolerance / _viewport.scale;

  @override
  void initState() {
    super.initState();
    // Made here rather than lazily: `createTicker` reads the ambient
    // `TickerMode`, and the first read must not be from `dispose`, where the
    // element is already deactivated and the lookup asserts.
    _edgeScrollTicker = createTicker(_handleEdgeScrollTick);
    _loadGridShader();
    _subscribeSketchRefresh();
  }

  void _subscribeSketchRefresh() {
    final refresh = widget.sketches?.refresh;
    if (identical(refresh, _sketchRefresh)) return;
    _sketchRefresh?.removeListener(_handleSketchRefresh);
    _sketchRefresh = refresh?..addListener(_handleSketchRefresh);
  }

  void _handleSketchRefresh() {
    _sketches.clear();
    if (mounted) setState(() {});
  }

  Future<void> _loadGridShader() async {
    await GridShader.load();
    if (!mounted) return;
    final shader = GridShader.createShader();
    if (shader == null) return;
    setState(() => _gridShader = shader);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveTheme();
  }

  @override
  void didUpdateWidget(NodeEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.theme != widget.theme) _resolveTheme();
    if (!identical(oldWidget.controller, widget.controller)) {
      // Everything cached below is keyed by node id, and the new document's
      // ids mean nothing to the old one. Revisions can coincide too, so the
      // path cache has to be told rather than left to notice.
      _slots.clear();
      _connectedPortsSource = null;
      _connectedPortsCache = const <String, Set<String>>{};
      _connections.invalidate();
      _sketches.clear();
      _nodesMounted = false;
      // And it has never been told the grid: `_resolveTheme` is skipped above
      // whenever the theme itself did not change, which is most swaps.
      _controller.reportGridStep(_theme.gridSpacing);
    }
    // A host that has started supplying its own leaves ours with nothing to
    // do; one that has stopped gets a fresh one on the next read.
    if (widget.minimapController != null && _ownedMinimap != null) {
      _ownedMinimap!.dispose();
      _ownedMinimap = null;
    }
    _subscribeSketchRefresh();
  }

  /// Cached so painters can compare themes by identity and skip repaints.
  void _resolveTheme() {
    final provided = widget.theme;
    final resolved =
        provided ??
        (Theme.of(context).brightness == Brightness.dark
            ? NodeEditorTheme.dark()
            : NodeEditorTheme.light());
    // Before the early return: an unchanged theme still has to reach a
    // controller that has not been told it. (A swap under a theme that did
    // not change is caught in `didUpdateWidget`, which never gets here.)
    _controller.reportGridStep(resolved.gridSpacing);
    if (resolved == _resolvedTheme) return;
    _resolvedTheme = resolved;
    _connections
      ..style = resolved.connectionStyle
      ..curvature = resolved.connectionCurvature
      ..stub = resolved.connectionStub
      ..cornerRadius = resolved.connectionCornerRadius
      ..arrowSpacing = resolved.connectionArrowSpacing
      ..maxArrows = resolved.connectionArrowMaxCount;
    _controller.camera.setScaleLimits(resolved.minScale, resolved.maxScale);
  }

  @override
  void dispose() {
    // Before the mixin's own dispose, which asserts that nothing is ticking.
    _edgeScrollTicker.dispose();
    _gridShader?.dispose();
    _sketchRefresh?.removeListener(_handleSketchRefresh);
    _focusNode.dispose();
    // Only ever the one made here: a host's controller outlives its editor.
    _ownedMinimap?.dispose();
    super.dispose();
  }

  // ------------------------------------------------------- coordinate space

  RenderBox? get _canvasBox =>
      _canvasKey.currentContext?.findRenderObject() as RenderBox?;

  Offset _toLocal(Offset globalPosition) =>
      _canvasBox?.globalToLocal(globalPosition) ?? globalPosition;

  Offset _toScene(Offset globalPosition) =>
      _viewport.toScene(_toLocal(globalPosition));

  // ------------------------------------------------------------ hit testing

  /// The port under [scenePoint], or null when handles are too small to aim
  /// at.
  ///
  /// Gated on the same threshold [PortsPainter] draws at, so a handle is
  /// grabbable exactly when it is visible. At 15% zoom the whole target is
  /// under two pixels across, and an invisible dot that still starts a wire is
  /// worse than one that is plainly not there yet.
  PortRef? _portAt(Offset scenePoint) {
    if (_viewport.scale < _theme.portMinScale) return null;
    return _controller.layout.portAt(scenePoint, radius: _theme.portHitRadius);
  }

  GraphNode? _nodeAt(Offset scenePoint) =>
      _controller.layout.nodeAt(scenePoint);

  /// The waypoint handle under [scenePoint], or null.
  ///
  /// Gated on the zoom the painter draws handles at, for the reason ports
  /// are: a handle too small to see must not be grabbable. The index narrows
  /// it to the wires whose bounds reach the pointer, and a handle sits on
  /// its wire, so those are the only wires that can have one there.
  WaypointRef? _waypointAt(Offset scenePoint) {
    if (_viewport.scale < ConnectionLabel.detailScaleThreshold) return null;
    final radius = _theme.waypointHitRadius / _viewport.scale;
    WaypointRef? best;
    var bestDistance = radius;
    final probe = Rect.fromCircle(center: scenePoint, radius: radius);
    for (final entry in _connections.entriesIn(probe)) {
      final waypoints = entry.value.connection.waypoints;
      for (final (index, point) in waypoints.indexed) {
        final distance = (point - scenePoint).distance;
        if (distance <= bestDistance) {
          bestDistance = distance;
          best = (connectionId: entry.key, index: index);
        }
      }
    }
    return best;
  }

  /// Where a waypoint dropped at [scenePoint] would land on [connectionId]:
  /// the nearest point of the curve as drawn, and its place in the run.
  RoutePoint? _routePointOn(String connectionId, Offset scenePoint) {
    final geometry = _connections[connectionId];
    if (geometry == null) return null;
    final ends = geometry.endpoints;
    return ConnectionPath.nearestOnRoute(
      scenePoint,
      from: ends.from,
      to: ends.to,
      fromSide: ends.fromSide,
      toSide: ends.toSide,
      via: geometry.connection.waypoints,
      style: _theme.connectionStyle,
      curvature: _theme.connectionCurvature,
      stub: _theme.connectionStub,
    );
  }

  /// Where a connection dragged from [source] would land, if anywhere.
  ///
  /// Falls back to the first compatible port of the node under the pointer, so
  /// dropping anywhere on a node wires it up.
  PortRef? _dropTargetAt(Offset scenePoint, PortRef source) {
    final port = _portAt(scenePoint);
    if (port != null) {
      return _controller.canConnect(source, port) ? port : null;
    }

    final node = _nodeAt(scenePoint);
    if (node == null) return null;
    return _firstCompatiblePort(node, source);
  }

  /// The first port on [node] a wire out of [source] is allowed to land on.
  ///
  /// Declaration order decides, so which port a node "catches with" is a
  /// property of its definition rather than of where the pointer happened to
  /// be. Shared by the drop-onto-a-node path and drop-to-create.
  PortRef? _firstCompatiblePort(GraphNode node, PortRef source) {
    for (final candidate in node.ports) {
      final ref = PortRef(node.id, candidate.id);
      if (_controller.canConnect(source, ref)) return ref;
    }
    return null;
  }

  // ------------------------------------------------------- canvas gestures

  bool get _additivePressed {
    final keyboard = HardwareKeyboard.instance;
    return keyboard.isShiftPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed;
  }

  /// The secondary button opens menus; it never drives a drag.
  ///
  /// Neither recogniser filters by button on its own, so without this a
  /// right-press over a handle starts a real wire, a right-drag on the canvas
  /// sweeps a selection, and a right-drag on a node moves it and pushes an
  /// undo entry — all while the menu the user asked for is trying to open.
  bool get _secondaryPressed => _pointerButtons & kSecondaryButton != 0;

  void _handleScaleStart(ScaleStartDetails details) {
    if (_touchNavigating) {
      _canvasGesture = _CanvasGesture.blocked;
      return;
    }
    // A trackpad's pan-zoom is the `Listener`'s alone (`_handlePanZoom*`).
    // The scale recogniser accepts it too, whatever `supportedDevices` says,
    // and acting on it here panned the camera twice and read the last mouse
    // press as where the gesture began — a swipe after a click on a handle
    // dragged a wire out of it.
    if (details.kind == PointerDeviceKind.trackpad) {
      _canvasGesture = _CanvasGesture.blocked;
      return;
    }
    if (_secondaryPressed) {
      _canvasGesture = _CanvasGesture.blocked;
      return;
    }
    _focusNode.requestFocus();
    _lastFocalPoint = details.localFocalPoint;
    _gestureStartScale = _viewport.scale;

    // A handle sits on its node's border, so half of it hangs outside the
    // node's gesture area and lands here instead.
    final port = _portAt(
      _viewport.toScene(_pointerDownPosition ?? details.localFocalPoint),
    );
    if (port != null) {
      _canvasGesture = _CanvasGesture.port;
      _handlePortDragStart(port);
      return;
    }

    final waypoint = _waypointAt(
      _viewport.toScene(_pointerDownPosition ?? details.localFocalPoint),
    );
    if (waypoint != null && details.pointerCount == 1) {
      _canvasGesture = _CanvasGesture.waypoint;
      _handleWaypointDragStart(waypoint);
      return;
    }

    final keyboard = HardwareKeyboard.instance;
    final marqueeIsDefault =
        widget.canvasDragBehavior == CanvasDragBehavior.marquee;

    // Navigation gestures always win: a touch drag, the middle button, held
    // space, or a second finger means the user wants to move the view.
    final navigating =
        _pointerKind == PointerDeviceKind.touch ||
        _pointerButtons & kMiddleMouseButton != 0 ||
        keyboard.isLogicalKeyPressed(LogicalKeyboardKey.space) ||
        details.pointerCount > 1;

    // A sketched node has no widget to catch its own press, so the canvas
    // moves it — as the node would have, and only where it would have.
    if (!navigating && details.pointerCount == 1) {
      final down = _pointerDownPosition ?? details.localFocalPoint;
      final node = _sketchedNodeAt(_viewport.toScene(down));
      if (node != null) {
        _canvasGesture = _CanvasGesture.node;
        _handleNodeDragStart(
          node,
          _canvasBox?.localToGlobal(down) ?? details.focalPoint,
          _additivePressed,
        );
        return;
      }
    }

    final marquee =
        !navigating && (marqueeIsDefault || keyboard.isShiftPressed);

    if (!marquee) {
      _canvasGesture = _CanvasGesture.pan;
      return;
    }

    // Shift is the additive modifier when it is not the thing that opted into
    // the marquee in the first place.
    _marqueeAdditive =
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        (marqueeIsDefault && keyboard.isShiftPressed);
    _marqueeBase = _marqueeAdditive
        ? Set<String>.of(_controller.selection.nodeIds)
        : const <String>{};

    // The rectangle stays hidden until the press turns into a real drag.
    _canvasGesture = _CanvasGesture.marquee;
    _marqueeAnchor = _viewport.toScene(
      _pointerDownPosition ?? details.localFocalPoint,
    );
    _marquee = null;
  }

  void _handleScaleUpdate(ScaleUpdateDetails details) {
    if (_canvasGesture == _CanvasGesture.blocked) return;
    if (_canvasGesture == _CanvasGesture.port ||
        _canvasGesture == _CanvasGesture.waypoint ||
        _canvasGesture == _CanvasGesture.node) {
      _dragTo(details.localFocalPoint);
      return;
    }
    if (_canvasGesture == _CanvasGesture.marquee) {
      // A second finger means the user wants to navigate, not select.
      if (details.pointerCount > 1) {
        _abandonMarquee();
        _lastFocalPoint = details.localFocalPoint;
        return;
      }

      _dragTo(details.localFocalPoint);
      return;
    }

    if (details.scale != 1.0) {
      _controller.camera.setScale(
        _gestureStartScale * details.scale,
        focalScreenPoint: details.localFocalPoint,
      );
    }
    _controller.camera.panBy(details.localFocalPoint - _lastFocalPoint);
    _lastFocalPoint = details.localFocalPoint;
  }

  void _handleScaleEnd(ScaleEndDetails details) {
    if (_canvasGesture == _CanvasGesture.blocked) {
      _canvasGesture = _CanvasGesture.none;
      return;
    }
    if (_canvasGesture == _CanvasGesture.port) {
      _canvasGesture = _CanvasGesture.none;
      _handlePortDragEnd();
      return;
    }
    if (_canvasGesture == _CanvasGesture.waypoint) {
      _canvasGesture = _CanvasGesture.none;
      _handleWaypointDragEnd();
      return;
    }
    if (_canvasGesture == _CanvasGesture.node) {
      _canvasGesture = _CanvasGesture.none;
      _handleNodeDragEnd();
      return;
    }
    // Selection was already applied live; ending only clears the overlay.
    _stopEdgeScroll();
    setState(() {
      _canvasGesture = _CanvasGesture.none;
      _marquee = null;
      _marqueeAnchor = null;
      _marqueeBase = const <String>{};
    });
  }

  /// Stretches the rectangle from its anchor to [localPosition], or reports
  /// false while the press is still inside the slop and nothing is drawn.
  ///
  /// The anchor is in scene space, so when the edge scroll moves the camera
  /// the corner the drag began at stays where it was in the graph and the
  /// rectangle grows to meet the pointer.
  bool _marqueeTo(Offset localPosition) {
    final anchor = _marqueeAnchor;
    if (anchor == null) return false;

    final travel = (localPosition - _viewport.toScreen(anchor)).distance;
    if (_marquee == null && travel < _marqueeSlop) return false;

    final rect = Rect.fromPoints(anchor, _viewport.toScene(localPosition));
    setState(() => _marquee = rect);
    // Selection follows the rectangle live, the way a desktop file manager
    // highlights as you sweep, rather than landing only on release.
    _controller.selection.selectNodes(<String>{
      ..._marqueeBase,
      ..._controller.layout.nodeIdsIn(rect),
    });
    return true;
  }

  /// Drops the rectangle and puts the selection back as it was.
  void _abandonMarquee() {
    if (_canvasGesture != _CanvasGesture.marquee) return;
    final base = _marqueeBase;
    _stopEdgeScroll();
    setState(() {
      _canvasGesture = _CanvasGesture.pan;
      _marquee = null;
      _marqueeAnchor = null;
      _marqueeBase = const <String>{};
    });
    _controller.selection.selectNodes(base);
  }

  /// The style captions are painted in, and therefore measured in.
  TextStyle _labelStyle() => DefaultTextStyle.of(
    context,
  ).style.copyWith(fontSize: 11, color: _theme.connectionColor);

  /// The captionable link whose caption was drawn under [localPosition].
  ///
  /// Captions are canvas text, so this asks [ConnectionLabel] for the very box
  /// the painter drew rather than guessing at one.
  String? _editableCaptionAt(Offset localPosition) {
    final registry = _controller.definitions;
    final visible = _viewport.visibleSceneRect(_viewportSize);
    final style = _labelStyle();

    for (final entry in _connections.entriesIn(visible)) {
      final connection = _controller.graph.connections[entry.key];
      if (connection == null) continue;
      if (!registry.allowsLabelEditing(connection)) continue;

      final caption = ConnectionLabel.captionFor(
        text: entry.value.caption,
        anchor: entry.value.labelAnchor,
        editable: true,
        viewport: _viewport,
        style: style,
      );
      if (caption != null && caption.rect.contains(localPosition)) {
        return entry.key;
      }
    }
    return null;
  }

  Future<void> _editConnectionLabel(String id) async {
    final connection = _controller.graph.connections[id];
    if (connection == null) return;
    _controller.selection.selectConnection(id);

    final handler = widget.onEditConnectionLabel;
    // Built before awaiting anything, so the context is never used across a gap.
    final pending = handler != null
        ? handler(context, connection)
        : showConnectionLabelEditor(
            context,
            initialValue: connection.label,
            title: _controller.definitions.editorTitleFor(
              connection,
              words: NodeEditorLocalizations.of(context),
            ),
          );

    final result = await pending;
    // The graph can have moved on while the modal was open.
    if (!mounted || result == null) return;
    _controller.setConnectionLabel(id, result);
  }

  void _handleCanvasTapUp(TapUpDetails details) {
    // A tap is not a drag, so `_handleScaleStart` never runs for one and
    // nothing else on this path would take focus. Without this, clicking a
    // connection selects it and then Delete does nothing — or worse, reaches
    // whatever the host had focused before and deletes something else.
    _focusNode.requestFocus();

    // Synthesised here for the reason `NodeView` gives: a
    // `DoubleTapGestureRecognizer` in the arena would hold every canvas tap
    // for the timeout, and a click that selected a wire a beat late would
    // read as a miss. Only counted at the same spot — two clicks on two
    // wires are two clicks.
    final now = DateTime.now();
    final previous = _lastCanvasTap;
    final doubled =
        previous != null &&
        now.difference(previous.at) <= kDoubleTapTimeout &&
        (previous.local - details.localPosition).distance <= kDoubleTapSlop;
    _lastCanvasTap = doubled ? null : (at: now, local: details.localPosition);

    final scene = _viewport.toScene(details.localPosition);

    // A sketch is on top of the wires as its card would be, and selects and
    // double-taps as the card does — see `NodeView._handleTap`.
    final sketched = _sketchedNodeAt(scene);
    if (sketched != null) {
      _handleNodeTap(sketched, _additivePressed);
      if (doubled) widget.onNodeDoubleTap?.call(sketched);
      return;
    }

    // A handle before its wire, or the wire would take every tap on one.
    // Double-clicked, it goes; single-clicked, its wire is selected.
    final waypoint = _waypointAt(scene);
    if (waypoint != null) {
      if (doubled) {
        _controller.removeWaypoint(waypoint.connectionId, waypoint.index);
      } else {
        _controller.selection.selectConnection(
          waypoint.connectionId,
          additive: _additivePressed,
        );
      }
      return;
    }

    // Before the curve test: a caption sits on its curve's midpoint, so the
    // curve would otherwise swallow every tap meant for the text.
    final caption = _editableCaptionAt(details.localPosition);
    if (caption != null) {
      unawaited(_editConnectionLabel(caption));
      return;
    }

    final hit = _connections.hitTest(scene, tolerance: _connectionTolerance);
    if (hit != null) {
      _controller.selection.selectConnection(hit, additive: _additivePressed);
      // Double-clicked, a wire takes a waypoint where it was clicked — on
      // the curve, not at the pointer, so the wire does not visibly jump to
      // meet a point a few pixels off it.
      if (doubled) {
        final at = _routePointOn(hit, scene);
        if (at != null) _controller.insertWaypoint(hit, at.index, at.position);
      }
      widget.onConnectionTap?.call(_controller.graph.connections[hit]!);
      return;
    }
    if (!_additivePressed) _controller.selection.clear();
    widget.onCanvasTap?.call(scene);
  }

  // A browser has no pan-zoom events: a trackpad reaches the web as wheel
  // events, and a two-finger swipe cannot be told from a mouse wheel. The
  // engine's `kind == trackpad` guess fails on Firefox by design, and a first
  // cut of this fix that trusted it still zoomed on a swipe on a real laptop.
  // So on the web every scroll pans, as legacy fl_nodes did,
  // and zoom is a pinch or a modified wheel — both of which the engine
  // already turns into a scale signal (a pinch *is* a ctrl-wheel). Command,
  // and control on a Mac where the engine leaves a physical one alone, zoom
  // a scroll that stayed a scroll. Native desktop keeps the wheel's zoom: its
  // trackpad is the pan-zoom pair below.
  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent && event is! PointerScaleEvent) return;
    // Scrolling over the panel must not zoom the canvas underneath it.
    if (_overMinimap(event.localPosition)) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (resolved) {
      final keyboard = HardwareKeyboard.instance;
      final zoomModifier = keyboard.isMetaPressed || keyboard.isControlPressed;
      switch (resolved) {
        case PointerScaleEvent(:final scale, :final localPosition):
          _controller.camera.zoomBy(scale, focalScreenPoint: localPosition);
        case PointerScrollEvent(:final scrollDelta)
            when (debugWheelPansOverride ?? kIsWeb) && !zoomModifier:
          _controller.camera.panBy(-scrollDelta);
        case PointerScrollEvent(:final scrollDelta, :final localPosition):
          if (keyboard.isShiftPressed) {
            _controller.camera.panBy(Offset(-scrollDelta.dy, 0));
            return;
          }
          final factor = math.exp(-scrollDelta.dy * widget.zoomSensitivity);
          _controller.camera.zoomBy(factor, focalScreenPoint: localPosition);
      }
    });
  }

  void _handlePanZoomStart(PointerPanZoomStartEvent event) {
    if (_overMinimap(event.localPosition)) return;
    _panZoomStart = _viewport;
    _panZoomLastPan = Offset.zero;
  }

  void _handlePanZoomUpdate(PointerPanZoomUpdateEvent event) {
    if (_overMinimap(event.localPosition)) return;
    if (defaultTargetPlatform == TargetPlatform.windows) {
      _applyDirectManipulation(event);
      return;
    }
    _controller.camera.panBy(event.localPan - _panZoomLastPan);
    _panZoomLastPan = event.localPan;
    if (event.scale != 1.0) {
      // `localPosition` is where the gesture began; the fingers are `localPan`
      // on from it, and what is under them is what has to stay there.
      _controller.camera.setScale(
        _panZoomStart.scale * event.scale,
        focalScreenPoint: event.localPosition + event.localPan,
      );
    }
  }

  // Windows means something else by the same event. Its `pan` is
  // DirectManipulation's content transform — the affine `x ↦ s·x + t` in the
  // window's coordinates, its scale taken about the fingers, so `t` already
  // holds the shift a pinch makes about them — and its `position` is wherever
  // the mouse cursor was. Read as a finger translation plus a zoom about that
  // position, a pinch threw the view by `centroid × (1 − scale)`: hundreds of
  // pixels on a wide window. So the transform is applied as it is, to the
  // viewport the gesture began on; the fingers' centroid is never needed.
  void _applyDirectManipulation(PointerPanZoomUpdateEvent event) {
    final s = event.scale;
    // The affine is in window coordinates; this is where ours begin in them.
    final origin = event.position - event.localPosition;
    final shift = event.pan + origin * (s - 1);
    final camera = _controller.camera;
    final scale = _panZoomStart.scale * s;
    if (scale >= camera.minScale && scale <= camera.maxScale) {
      camera.viewport = ViewportTransform(
        offset: _panZoomStart.offset * s + shift,
        scale: scale,
      );
      return;
    }
    // Past a zoom limit, stop at it about the point the pinch holds still —
    // the affine's fixed point, `shift / (1 − s)`.
    final pinned = (1 - s).abs() < 1e-6 ? event.localPosition : shift / (1 - s);
    camera.viewport = _panZoomStart.zoomedAt(
      pinned,
      scale.clamp(camera.minScale, camera.maxScale),
    );
  }

  void _handleHover(PointerHoverEvent event) {
    if (_pendingSource != null || _canvasGesture != _CanvasGesture.none) return;
    // Otherwise moving across the panel highlights ports and wires beneath it,
    // and changes the cursor over a panel that is not showing them.
    if (_overMinimap(event.localPosition)) return;
    final scene = _viewport.toScene(event.localPosition);

    // A painted handle has no MouseRegion of its own, so its hover state is
    // picked here alongside the connections'. Port, then waypoint, then
    // wire: the order every press uses.
    final port = _portAt(scene);
    final waypoint = port != null ? null : _waypointAt(scene);
    final hit = port != null || waypoint != null
        ? null
        : _connections.hitTest(scene, tolerance: _connectionTolerance);
    if (hit == _hoveredConnectionId &&
        port == _hoveredPort &&
        waypoint == _hoveredWaypoint) {
      return;
    }
    setState(() {
      _hoveredConnectionId = hit;
      _hoveredPort = port;
      _hoveredWaypoint = waypoint;
    });
  }

  /// What to show over the hovered handle, or null for nothing.
  ///
  /// Asked on every build rather than cached with the hover: the answer is the
  /// host's and may depend on the port's own state, and a stale label over a
  /// live handle is worse than one computed twice.
  _PortTip? _portTooltip(ViewportTransform viewport) {
    final ask = widget.portTooltip;
    final ref = _hoveredPort;
    if (ask == null || ref == null) return null;
    final node = _controller.graph.nodes[ref.nodeId];
    final port = node?.portById(ref.portId);
    if (node == null || port == null) return null;
    final text = ask(node, port);
    if (text == null || text.isEmpty) return null;
    final centre = _controller.layout.portPosition(ref);
    if (centre == null) return null;
    return _PortTip(viewport.toScreen(centre), text);
  }

  // --------------------------------------------------------- node gestures

  void _handleNodeTap(GraphNode node, bool additive) {
    if (_touchNavigating) return;
    // Clicking the node's own chrome takes focus back from anything inside it,
    // so canvas shortcuts apply again.
    _focusNode.requestFocus();
    if (additive) {
      _controller.selection.toggleNode(node.id);
    } else {
      _controller.selection.selectNode(node.id);
    }
    widget.onNodeTap?.call(node);
  }

  void _handleNodeDragStart(
    GraphNode node,
    Offset globalPosition,
    bool additive,
  ) {
    if (_secondaryPressed || _touchNavigating) return;
    _focusNode.requestFocus();

    // The handles painted on this node's border are inside its gesture area,
    // so this recogniser wins the press for them too. Ask before assuming the
    // user meant to move the node.
    final port = _portAt(_toScene(globalPosition));
    if (port != null) {
      _handlePortDragStart(port);
      return;
    }
    // A node that does not move is not selected by a pan either, as it was
    // not before every node handed its pans on for the sake of its handles.
    if (!node.draggable) return;

    if (!_controller.selection.containsNode(node.id)) {
      if (additive) {
        _controller.selection.toggleNode(node.id);
      } else {
        _controller.selection.selectNode(node.id);
      }
    }

    _beginNodeDrag(globalPosition);
  }

  /// Starts moving everything selected, frames included, as one undo step.
  ///
  /// Shared by the node path and the group handle: a group drag is a node drag
  /// over a different set, and there is nothing else to it.
  void _beginNodeDrag(Offset globalPosition) {
    final ids = <String>{
      for (final id in _controller.selection.nodeIdsWithGroups)
        if (_controller.graph.nodes[id]?.draggable ?? false) id,
    };
    if (ids.isEmpty) return;

    _controller.history.beginTransaction();
    setState(() {
      _draggingNodeIds = ids;
      _nodeDragOrigin = _toScene(globalPosition);
      _nodeDragStartPositions = <String, Offset>{
        for (final id in ids) id: _controller.graph.nodes[id]!.position,
      };
    });
  }

  // -------------------------------------------------------- group gestures

  void _handleGroupTap(NodeGroup group, bool additive) {
    if (_touchNavigating) return;
    _focusNode.requestFocus();
    if (additive) {
      _controller.selection.toggleGroup(group.id);
    } else {
      _controller.selection.selectGroup(group.id);
    }
  }

  void _handleGroupDragStart(
    NodeGroup group,
    Offset globalPosition,
    bool additive,
  ) {
    if (_secondaryPressed || _touchNavigating) return;
    _focusNode.requestFocus();
    if (!_controller.selection.containsGroup(group.id)) {
      if (additive) {
        _controller.selection.toggleGroup(group.id);
      } else {
        _controller.selection.selectGroup(group.id);
      }
    }
    _beginNodeDrag(globalPosition);
  }

  void _handleGroupSecondaryTap(NodeGroup group, Offset globalPosition) {
    if (!_controller.selection.containsGroup(group.id)) {
      _controller.selection.selectGroup(group.id);
    }
    _openMenu(
      NodeMenuGroupTarget(group, _toScene(globalPosition)),
      globalPosition,
    );
  }

  Future<void> _renameGroup(NodeGroup group) async {
    final name = await showGroupNameEditor(context, initialValue: group.name);
    if (name == null || !mounted) return;
    _controller.renameGroup(group.id, name);
  }

  void _handleNodeDragUpdate(Offset globalPosition) =>
      _dragTo(_toLocal(globalPosition));

  /// Carries whichever drag is in progress — a wire, a handle, the
  /// selection or the marquee — to [localPosition], and notes where that is for the edge
  /// scroll.
  ///
  /// One funnel for both, because both arrive here twice over: from the
  /// pointer moving, and from [_handleEdgeScrollTick] with a pointer that has
  /// not. A drag that is over by the time the pointer speaks again — cancelled
  /// with Escape, say — stops the scroll rather than leaving the camera
  /// drifting on its own.
  void _dragTo(Offset localPosition) {
    final scene = _viewport.toScene(localPosition);
    if (_pendingSource != null) {
      _handlePortDragUpdate(scene);
    } else if (_draggingWaypoint != null) {
      _handleWaypointDragUpdate(scene);
    } else if (_nodeDragOrigin case final Offset origin) {
      final delta = scene - origin;
      _controller.moveNodes(<String, Offset>{
        for (final entry in _nodeDragStartPositions.entries)
          entry.key: entry.value + delta,
      });
    } else if (_canvasGesture != _CanvasGesture.marquee ||
        !_marqueeTo(localPosition)) {
      // A marquee still inside its slop is a click so far, and a press near
      // the edge must not scroll before it has become a drag.
      _stopEdgeScroll();
      return;
    }
    _trackEdgeScroll(localPosition);
  }

  void _handleNodeDragEnd() {
    if (_pendingSource != null) {
      _handlePortDragEnd();
      return;
    }
    _stopEdgeScroll();
    if (_nodeDragOrigin == null) return;
    _controller.history.commitTransaction();
    setState(() {
      _draggingNodeIds = const <String>{};
      _nodeDragOrigin = null;
      _nodeDragStartPositions = const <String, Offset>{};
    });
  }

  // ------------------------------------------------------------ waypoints

  /// Starts dragging a handle along its wire, as one undo step.
  ///
  /// The wire is selected on the way, as a node is by a drag: the handle is
  /// the wire's, and what the drag is about should be lit.
  void _handleWaypointDragStart(WaypointRef waypoint) {
    _controller.selection.selectConnection(waypoint.connectionId);
    _controller.history.beginTransaction();
    setState(() => _draggingWaypoint = waypoint);
  }

  void _handleWaypointDragUpdate(Offset scene) {
    final waypoint = _draggingWaypoint;
    if (waypoint == null) return;
    _controller.moveWaypoint(
      waypoint.connectionId,
      waypoint.index,
      _placeWaypoint(waypoint, scene),
    );
  }

  /// Where a dragged handle goes: its neighbours' row or column on whichever
  /// axes claim one, the grid on the rest.
  ///
  /// The order is the whole of it, and it is per axis rather than one answer
  /// for the point. Alignment is asked about the *raw* pointer, because its
  /// tolerance is a few screen pixels and a grid step is tens of scene units
  /// — snapping first would hand it a point its neighbour is never near
  /// enough to, and the alignment would silently stop firing rather than
  /// losing to the grid. An axis it does claim keeps that value untouched: a
  /// corner with no jog beats a corner on a line.
  Offset _placeWaypoint(WaypointRef waypoint, Offset scene) {
    final aligned = _alignedWaypoint(waypoint, scene);
    final step = _controller.snapStep;
    return Offset(
      aligned.x ?? GridSnap.axis(scene.dx, step),
      aligned.y ?? GridSnap.axis(scene.dy, step),
    );
  }

  /// Which of [scene]'s axes lie within `waypointAlignSnap` of a neighbour's,
  /// and the value each takes, for an orthogonal wire. Null is unclaimed.
  ///
  /// A handle there is a corner, and a corner a pixel off the row of the
  /// point before it draws a one-pixel jog that no amount of care with the
  /// mouse removes. The neighbours are the points either side in the run —
  /// the ports at the two ends — and each axis snaps on its own, so a
  /// handle can share a row with one neighbour and a column with the other,
  /// which is exactly the corner between them.
  ({double? x, double? y}) _alignedWaypoint(
    WaypointRef waypoint,
    Offset scene,
  ) {
    const none = (x: null, y: null);
    if (_theme.connectionStyle != ConnectionStyle.orthogonal) return none;
    final tolerance = _theme.waypointAlignSnap / _viewport.scale;
    if (tolerance <= 0) return none;
    final connection = _controller.graph.connections[waypoint.connectionId];
    if (connection == null) return none;

    final layout = _controller.layout;
    final before = waypoint.index == 0
        ? layout.portPosition(connection.from)
        : connection.waypoints[waypoint.index - 1];
    final after = waypoint.index == connection.waypoints.length - 1
        ? layout.portPosition(connection.to)
        : connection.waypoints[waypoint.index + 1];

    // Null is "this axis is free", which is not the same as an axis that
    // aligned to a neighbour already exactly level with it. Inferring the
    // claim from a changed coordinate would read that case as free and snap
    // it to the grid — breaking an alignment on the one frame the user had it
    // perfect.
    double? x;
    double? y;
    for (final neighbour in <Offset?>[before, after]) {
      if (neighbour == null) continue;
      if ((neighbour.dx - scene.dx).abs() <= tolerance) x = neighbour.dx;
      if ((neighbour.dy - scene.dy).abs() <= tolerance) y = neighbour.dy;
    }
    return (x: x, y: y);
  }

  void _handleWaypointDragEnd() {
    _stopEdgeScroll();
    if (_draggingWaypoint == null) return;
    _controller.history.commitTransaction();
    setState(() => _draggingWaypoint = null);
  }

  // ---------------------------------------------------------- edge scroll

  /// Reads the pull at [localPosition] and starts or stops the ticker to
  /// match. The velocity is re-read on every pointer event, so a drag that
  /// eases back from the edge slows before it stops.
  void _trackEdgeScroll(Offset localPosition) {
    _dragPointer = localPosition;
    final velocity =
        widget.edgeScroll?.velocityAt(localPosition, _viewportSize) ??
        Offset.zero;
    _edgeScrollVelocity = velocity;
    if (velocity == Offset.zero) {
      _edgeScrollTicker.stop();
    } else if (!_edgeScrollTicker.isActive) {
      _edgeScrollElapsed = Duration.zero;
      _edgeScrollTicker.start();
    }
  }

  void _stopEdgeScroll() {
    _edgeScrollTicker.stop();
    _edgeScrollVelocity = Offset.zero;
    _dragPointer = null;
  }

  void _handleEdgeScrollTick(Duration elapsed) {
    final pointer = _dragPointer;
    if (pointer == null || _edgeScrollVelocity == Offset.zero) {
      _stopEdgeScroll();
      return;
    }
    final seconds =
        (elapsed - _edgeScrollElapsed).inMicroseconds /
        Duration.microsecondsPerSecond;
    _edgeScrollElapsed = elapsed;
    // A stalled frame is not a leap: the step is capped so a hitch cannot
    // fling the canvas further than a few frames' worth.
    final step = math.min(seconds, 1 / 20);
    if (step <= 0) return;

    // The pull points at the edge; the content has to come the other way.
    _controller.camera.panBy(-_edgeScrollVelocity * step);
    // The pointer is where it was; what is under it is not.
    _dragTo(pointer);
  }

  // ------------------------------------------------------------- resizing

  /// The node whose corner is being dragged: the box it started at, and the
  /// pointer it started from.
  ({String id, Size size, Offset origin})? _resize;

  /// Starts resizing [node] from its bottom-right corner, as one undo step.
  ///
  /// The width is the node's own. The height is a floor —
  /// [GraphNode.minHeight] — under what the definition or the content already
  /// says: the corner adds room below the rows and never takes it away, so
  /// the handles stay on the rows they were wired to. Dragged back to the
  /// natural height or under it, the floor is cleared rather than left as a
  /// number that happens to equal it, so a card that later loses a row is
  /// free to shrink.
  void _handleNodeResizeStart(GraphNode node, Offset globalPosition) {
    if (_secondaryPressed || _touchNavigating) return;
    _focusNode.requestFocus();
    _controller.history.beginTransaction();
    _resize = (
      id: node.id,
      size: _controller.layout.sizeOf(node),
      origin: globalPosition,
    );
  }

  void _handleNodeResizeUpdate(Offset globalPosition) {
    final resize = _resize;
    if (resize == null) return;
    final node = _controller.graph.nodes[resize.id];
    final definition = _controller.definitions[node?.type ?? ''];
    if (node == null || definition == null) return;

    // Pointer deltas arrive in screen pixels; the box lives in scene units.
    final delta = (globalPosition - resize.origin) / _viewport.scale;
    final step = _controller.snapStep;

    // The *edge* is what lands on a line, not the extent. Rounding a width
    // puts the right edge on a line only for a card whose left edge is
    // already on one, and nothing ever pulls an existing node's position onto
    // the grid behind the user's back — the toggle can be switched on over a
    // graph laid out without it.
    double edge(double origin, double extent) =>
        GridSnap.axis(origin + extent, step) - origin;

    final width = edge(
      node.position.dx,
      resize.size.width + delta.dx,
    ).clamp(definition.resizeFloor, definition.maxWidth ?? double.infinity);
    final natural = _controller.layout.anchorSizeOf(node).height;
    final wanted = edge(
      node.position.dy,
      resize.size.height + delta.dy,
    ).clamp(natural, definition.maxHeight ?? double.infinity);
    final double? floor = wanted > natural ? wanted : null;

    if (width == node.width && floor == node.minHeight) return;
    _controller.updateNode(
      resize.id,
      (node) => node.copyWith(width: width).withMinHeight(floor),
    );
  }

  void _handleNodeResizeEnd() {
    if (_resize == null) return;
    _controller.history.commitTransaction();
    _resize = null;
  }

  // ------------------------------------------------------ two-finger touch

  // A two-finger touch is the camera's, wherever the fingers land. The canvas
  // recogniser only hears fingers on empty canvas — a card above it in the
  // stack takes its own — so two fingers on a card were two drags of the card
  // and a pinch there threw it. The root `Listener` hears every finger, so it
  // owns the pinch: the second finger undoes whatever the first one started,
  // and nothing new starts until the last one lifts.
  void _handleTouchDown(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.touch) return;
    _touches[event.pointer] = event.localPosition;
    if (_touches.length == 2) _beginPinch();
  }

  void _handleTouchMove(PointerMoveEvent event) {
    if (!_touches.containsKey(event.pointer)) return;
    _touches[event.pointer] = event.localPosition;
    final pinch = _pinch;
    if (pinch == null) return;
    final (:centroid, :span) = _spread();
    final camera = _controller.camera;
    final scale = pinch.span == 0
        ? pinch.viewport.scale
        : (pinch.viewport.scale * span / pinch.span).clamp(
            camera.minScale,
            camera.maxScale,
          );
    // What was under the fingers' midpoint stays under it as it travels.
    final under = pinch.viewport.toScene(pinch.centroid);
    camera.viewport = ViewportTransform(
      offset: centroid - under * scale,
      scale: scale,
    );
  }

  void _handleTouchUp(PointerEvent event) {
    if (_touches.remove(event.pointer) == null) return;
    // A third finger leaving keeps the pinch; the second ends it, and a
    // finger set down again starts a fresh one from where the camera is.
    if (_touches.length < 2) _pinch = null;
    if (_touches.isEmpty) _touchNavigating = false;
  }

  ({Offset centroid, double span}) _spread() {
    final [a, b, ...] = _touches.values.toList();
    return (centroid: (a + b) / 2, span: (a - b).distance);
  }

  void _beginPinch() {
    if (!_touchNavigating) {
      _touchNavigating = true;
      _abandonTouchGesture();
    }
    final (:centroid, :span) = _spread();
    _pinch = (viewport: _viewport, centroid: centroid, span: span);
  }

  /// Takes back whatever the first finger had begun, as if it never had.
  void _abandonTouchGesture() {
    _stopEdgeScroll();
    if (_canvasGesture != _CanvasGesture.none) {
      _canvasGesture = _CanvasGesture.blocked;
    }
    if (_pending != null) _clearPendingConnection();
    if (_nodeDragOrigin != null) {
      _controller.history.cancelTransaction();
      setState(() {
        _draggingNodeIds = const <String>{};
        _nodeDragOrigin = null;
        _nodeDragStartPositions = const <String, Offset>{};
      });
    }
    if (_draggingWaypoint != null) {
      _controller.history.cancelTransaction();
      setState(() => _draggingWaypoint = null);
    }
    if (_resize != null) {
      _controller.history.cancelTransaction();
      _resize = null;
    }
  }

  // --------------------------------------------------- connection gestures

  /// Starts dragging a wire out of [ref].
  ///
  /// Called from whichever gesture won the press — the node's own recogniser
  /// when the handle sits over its body, the canvas one when it sits just
  /// outside. Handles are no longer widgets, so neither of those knows it was
  /// aiming at a port until it asks.
  void _handlePortDragStart(PortRef ref) {
    final origin = _controller.layout.portPosition(ref);
    final port = _controller.graph.nodes[ref.nodeId]?.portById(ref.portId);
    if (origin == null || port == null) return;
    setState(() {
      _pendingSource = ref;
      _pendingTarget = null;
      _pending = PendingConnection(
        origin: origin,
        pointer: origin,
        originSide: port.side,
      );
    });
  }

  void _handlePortDragUpdate(Offset scene) {
    final source = _pendingSource;
    final pending = _pending;
    if (source == null || pending == null) return;

    final target = _dropTargetAt(scene, source);
    // Only flag invalidity when the pointer is actually over something.
    final overPort = _portAt(scene) != null || _nodeAt(scene) != null;

    setState(() {
      _pendingTarget = target;
      _pending = PendingConnection(
        origin: pending.origin,
        pointer: scene,
        originSide: pending.originSide,
        isValidTarget: target != null || !overPort,
        snappedTo: target == null
            ? null
            : _controller.layout.portPosition(target),
      );
    });
  }

  void _handlePortDragEnd() {
    // Whatever the wire does next, nobody is holding it.
    _stopEdgeScroll();
    final source = _pendingSource;
    final target = _pendingTarget;
    final pending = _pending;

    if (source != null && target != null) {
      final id = _controller.connect(source, target);
      if (id != null) {
        widget.onConnectionCreated?.call(_controller.graph.connections[id]!);
      }
    } else if (source != null && pending != null) {
      if (_handleConnectionDrop(source, pending.pointer)) {
        // The Create menu is up at the drop point. The wire stays drawn,
        // frozen where it was let go, until the menu closes — the gesture is
        // not over from where the person sits, and a wire that vanished the
        // moment the menu appeared read as the drop having failed. Only the
        // drag ends here: the source and target go, so a pointer moving over
        // the menu cannot go on steering a wire nobody is holding.
        setState(() {
          _pendingSource = null;
          _pendingTarget = null;
        });
        return;
      }
    }
    _clearPendingConnection();
  }

  /// A wire let go with nothing under it.
  ///
  /// Either the host's hook, or — when `createOnDrop` is on — the Create menu
  /// at the drop point, which then wires up whatever it made. Never both: one
  /// gesture must not be able to produce two nodes.
  ///
  /// True when the menu was opened, which is the caller's cue to keep the
  /// wire on screen until it closes.
  bool _handleConnectionDrop(PortRef source, Offset scenePosition) {
    final menus = widget.contextMenus;
    if (menus == null || !menus.createOnDrop) {
      widget.onConnectionDropped?.call(source, scenePosition);
      return false;
    }

    final request = _menuRequest(NodeMenuCanvasTarget(scenePosition));
    final entries = menus.createEntriesFor(request, (type) {
      // One transaction, so undo takes back the node and its wire together —
      // half a dropped connection is not a state worth stopping at.
      _controller.history.beginTransaction();
      final id = NodeEditorMenus.createNode(request, type);
      final created = _controller.graph.nodes[id];
      final target = created == null
          ? null
          : _firstCompatiblePort(created, source);
      if (target != null) _controller.connect(source, target);
      _controller.history.commitTransaction();
    });

    final host = _menuHostKey.currentState;
    if (host == null) return false;
    return host.open(entries, _viewport.toScreen(scenePosition));
  }

  /// The menu has gone, however it went: chosen, dismissed, or closed by a
  /// click elsewhere.
  ///
  /// Two things, and both belong to the editor rather than to the host widget:
  /// the canvas takes focus back, since its shortcuts are gated on holding it
  /// and the menu took it; and a wire held on screen for a create-on-drop is
  /// let go of — the real wire, if one was made, is in the graph by now.
  void _handleMenuClosed() {
    _focusNode.requestFocus();
    _clearPendingConnection();
  }

  void _clearPendingConnection() {
    _stopEdgeScroll();
    if (_pendingSource == null && _pending == null) return;
    setState(() {
      _pendingSource = null;
      _pendingTarget = null;
      _pending = null;
    });
  }

  // ----------------------------------------------------------------- menus

  /// Routes a secondary tap to whatever is under it.
  ///
  /// Priority is port, then node, then link, then canvas — the same order the
  /// primary path already uses, and it matters most for ports: half of a
  /// handle hangs outside its node, so the two halves of one dot arrive here
  /// from two different recognisers.
  void _handleSecondaryTap(Offset globalPosition, {GraphNode? onNode}) {
    final scene = _toScene(globalPosition);

    final port = _portAt(scene);
    if (port != null) {
      if (widget.onPortSecondaryTap != null) {
        widget.onPortSecondaryTap!(port, globalPosition);
        return;
      }
      _openMenu(NodeMenuPortTarget(port, scene), globalPosition);
      return;
    }

    if (onNode != null) {
      if (widget.onNodeSecondaryTap != null) {
        widget.onNodeSecondaryTap!(onNode, globalPosition);
        return;
      }
      // Selection-based entries are only honest if something is selected.
      // A node already in a multi-selection keeps it, so "Delete" on one of
      // five deletes five, which is what having selected them meant.
      if (!_controller.selection.containsNode(onNode.id)) {
        _controller.selection.selectNode(onNode.id);
      }
      _openMenu(NodeMenuNodeTarget(onNode, scene), globalPosition);
      return;
    }

    // A handle is its wire's, so it gets the wire's menu with a line about
    // the handle — and the host's wire hook, which is told about the wire.
    final waypoint = _waypointAt(scene);
    final connectionId =
        waypoint?.connectionId ??
        _connections.hitTest(scene, tolerance: _connectionTolerance);
    final connection = connectionId == null
        ? null
        : _controller.graph.connections[connectionId];
    if (connection != null) {
      if (widget.onConnectionSecondaryTap != null) {
        widget.onConnectionSecondaryTap!(connection, globalPosition);
        return;
      }
      _controller.selection.selectConnection(connection.id);
      _openMenu(
        NodeMenuConnectionTarget(
          connection,
          scene,
          waypoint: waypoint?.index,
          insertion: waypoint == null
              ? _routePointOn(connection.id, scene)
              : null,
        ),
        globalPosition,
      );
      return;
    }

    if (widget.onCanvasSecondaryTap != null) {
      widget.onCanvasSecondaryTap!(scene, globalPosition);
      return;
    }
    _openMenu(NodeMenuCanvasTarget(scene), globalPosition);
  }

  void _openMenu(NodeMenuTarget target, Offset globalPosition) {
    final menus = widget.contextMenus;
    if (menus == null) return;
    _menuHostKey.currentState?.open(
      menus.entriesFor(_menuRequest(target)),
      _toLocal(globalPosition),
    );
  }

  NodeMenuRequest _menuRequest(NodeMenuTarget target) => NodeMenuRequest(
    controller: _controller,
    target: target,
    viewportSize: viewportSize,
    describeNode: _describeNode,
    renameGroup: _renameGroup,
    newProject: _newProject,
    openProject: _openProject,
    saveProject: _saveProject,
    localizations: NodeEditorLocalizations.of(context),
  );

  void _describeNode(GraphNode node, String description) {
    unawaited(
      showNodeDescription(
        context,
        description: description,
        title: _controller.definitions[node.type]?.label ?? node.type,
        builder: widget.descriptionBuilder,
      ),
    );
  }

  void _reportMenuError(Object error, StackTrace stackTrace) {
    final onError = widget.contextMenus?.onError;
    if (onError != null) {
      onError(error, stackTrace);
      return;
    }
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'fl_nodes_v2',
        context: ErrorDescription('while running a context menu action'),
      ),
    );
  }

  Future<void> _newProject() async {
    // Discarding unsaved work silently, from a menu one keystroke away from
    // "Save", is the one action here that cannot be undone.
    if (_controller.project.isDirty) {
      final words = NodeEditorLocalizations.of(context);
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(words.discardChangesTitle),
          content: Text(words.discardChangesMessage),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(words.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(words.discardConfirm),
            ),
          ],
        ),
      );
      if (discard != true || !mounted) return;
    }
    _controller.project.reset();
  }

  Future<void> _openProject() async {
    try {
      await _controller.project.load();
    } catch (error, stackTrace) {
      if (!mounted) return;
      _reportMenuError(error, stackTrace);
    }
  }

  Future<void> _saveProject() async {
    try {
      await _controller.project.save();
    } catch (error, stackTrace) {
      if (!mounted) return;
      _reportMenuError(error, stackTrace);
    }
  }

  // -------------------------------------------------------------- keyboard

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    // Before anything else, and before the host's shortcut switch: the menu
    // anchors to a point rather than to the canvas, so its own Escape handling
    // is not above us in the focus chain and this key would otherwise reach
    // the canvas and clear the selection with the menu still up.
    if (_menuController.isOpen) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        _menuController.close();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (!widget.enableKeyboardShortcuts) return KeyEventResult.ignored;

    // Only act when the canvas itself holds focus, never when something inside
    // a node does. A text field leaves backspace unhandled once there is
    // nothing left to delete, and the event then bubbles up here — which would
    // delete the node the field belongs to.
    if (!node.hasPrimaryFocus) return KeyEventResult.ignored;

    final keyboard = HardwareKeyboard.instance;
    final command = keyboard.isControlPressed || keyboard.isMetaPressed;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.delete ||
        key == LogicalKeyboardKey.backspace) {
      _controller.selection.deleteSelected();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (_pending != null) {
        _clearPendingConnection();
      } else if (_canvasGesture == _CanvasGesture.marquee) {
        _abandonMarquee();
      } else {
        _controller.selection.clear();
      }
      return KeyEventResult.handled;
    }
    if (command && key == LogicalKeyboardKey.keyA) {
      _controller.selection.selectAll();
      return KeyEventResult.handled;
    }
    if (command && key == LogicalKeyboardKey.keyZ) {
      keyboard.isShiftPressed
          ? _controller.history.redo()
          : _controller.history.undo();
      return KeyEventResult.handled;
    }
    if (command && key == LogicalKeyboardKey.keyY) {
      _controller.history.redo();
      return KeyEventResult.handled;
    }
    if (command && key == LogicalKeyboardKey.keyC) {
      _controller.clipboard.copy();
      return KeyEventResult.handled;
    }
    if (command && key == LogicalKeyboardKey.keyX) {
      _controller.clipboard.cut();
      return KeyEventResult.handled;
    }
    if (command && key == LogicalKeyboardKey.keyV) {
      _pasteFromClipboard();
      return KeyEventResult.handled;
    }
    if (command && key == LogicalKeyboardKey.keyD) {
      _controller.clipboard.duplicate();
      return KeyEventResult.handled;
    }
    if (command && key == LogicalKeyboardKey.keyG) {
      _controller.groupSelection();
      return KeyEventResult.handled;
    }

    final nudge = _nudgeFor(key);
    if (nudge != null && _controller.selection.nodeIds.isNotEmpty) {
      // Shift is the fine nudge, and with snapping on it also means *ignore
      // the grid*: one scene unit rounded to a grid step is a guaranteed
      // no-op, so honouring the preference here would delete the keybinding
      // rather than refine it.
      final fine = keyboard.isShiftPressed;
      final grid = _controller.snapStep;
      // The fallback has to survive on its own. Reaching for `snapStep` here
      // would make the step zero whenever the toggle is off, and the arrow
      // keys would stop moving anything at all.
      final step = fine ? 1.0 : (grid > 0 ? grid : 8.0);
      _controller.translateNodes(
        _controller.selection.nodeIds.toList(),
        nudge * step,
        snap: !fine,
      );
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  /// Asks the system clipboard first so a selection copied in another window
  /// arrives, falling back to the in-process buffer — which is all there is
  /// when the host configured no codec.
  ///
  /// A key press has nowhere to return a failure to, and dropping it would
  /// leave Ctrl+V looking broken when a document on the clipboard cannot be
  /// read. Reporting it puts the reason in the console and in front of any
  /// error handler the app installed. A host that wants to *show* the failure
  /// calls [NodeEditorClipboard.pasteFromSystem] itself and catches it.
  Future<void> _pasteFromClipboard() async {
    try {
      await _controller.clipboard.pasteFromSystem();
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'fl_nodes_v2',
          context: ErrorDescription('pasting from the system clipboard'),
        ),
      );
    }
  }

  static Offset? _nudgeFor(LogicalKeyboardKey key) => switch (key) {
    LogicalKeyboardKey.arrowLeft => const Offset(-1, 0),
    LogicalKeyboardKey.arrowRight => const Offset(1, 0),
    LogicalKeyboardKey.arrowUp => const Offset(0, -1),
    LogicalKeyboardKey.arrowDown => const Offset(0, 1),
    _ => null,
  };

  // ----------------------------------------------------------- public API

  /// The most recent size of the canvas, for callers driving
  /// [NodeEditorCamera.fitToContent] from outside.
  Size get viewportSize => _viewportSize;

  /// The cache backing connection painting and picking. Exposed for
  /// diagnostics: [ConnectionLayout.rebuildCount] shows how often paths are
  /// actually being recomputed.
  ConnectionLayout get connectionLayout => _connections;

  /// How many nodes the editor is currently holding per-node widget state for.
  ///
  /// Should track the number on screen, not the number in the document.
  @visibleForTesting
  int get debugTrackedNodeCount => _slots.length;

  /// The cached minimap panel, for the isolation test: a pan must hand back
  /// the identical widget, or the panel's chrome is being rebuilt every frame.
  @visibleForTesting
  Object? get debugMinimapPanel => _minimapSlot.view;

  /// Frames the whole graph in the current viewport.
  ///
  /// Auto-height nodes only report their real size after a layout pass, so
  /// this waits for the measurements to land before committing to a zoom —
  /// otherwise the first fit is computed against fallback heights. The retry
  /// is bounded, since a node that stays culled never reports at all.
  void fitToContent({
    EdgeInsets padding = const EdgeInsets.all(48),
    double maxScale = 1.0,
  }) {
    _pendingFitAttempts = 3;
    _attemptFit(padding, maxScale);
  }

  int _pendingFitAttempts = 0;

  void _attemptFit(EdgeInsets padding, double maxScale) {
    if (_controller.layout.hasUnmeasuredNodes && _pendingFitAttempts > 0) {
      _pendingFitAttempts--;
      // Registering a post-frame callback does not itself request a frame, and
      // an idle editor may not schedule one on its own.
      WidgetsBinding.instance
        ..addPostFrameCallback((_) {
          if (mounted) _attemptFit(padding, maxScale);
        })
        ..scheduleFrame();
      return;
    }
    _controller.camera.fitToContent(
      _viewportSize,
      padding: padding,
      maxScale: maxScale,
    );
  }

  // ----------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    return NodeEditorScope(
      controller: _controller,
      theme: _theme,
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) => LayoutBuilder(
          builder: (context, constraints) {
            _viewportSize = constraints.biggest;
            return _buildCanvas(constraints.biggest);
          },
        ),
      ),
    );
  }

  Widget _buildCanvas(Size size) {
    final viewport = _viewport;
    final theme = _theme;
    // Cheap when nothing moved: compares one revision counter.
    _connections.sync(_controller);

    // Culled once and shared: the node layer builds these, and the port
    // painter draws their handles over the top.
    final visible = viewport.visibleSceneRect(size);
    final drawn = _controller.layout.nodesIn(
      visible.inflate(theme.portHitRadius * 2),
    );
    // Asked for separately: a frame reaches beyond its members, and two of
    // them either side of the screen leave it crossing a viewport that neither
    // node is in.
    final groups = _controller.layout.groupsIn(visible);
    final connected = _connectedPorts();

    return Focus(
      focusNode: _focusNode,
      autofocus: widget.autofocus,
      onKeyEvent: _handleKeyEvent,
      child: Listener(
        onPointerDown: (event) {
          _pointerButtons = event.buttons;
          _pointerKind = event.kind;
          _pointerDownPosition = event.localPosition;
          _handleTouchDown(event);
        },
        onPointerMove: _handleTouchMove,
        onPointerUp: _handleTouchUp,
        onPointerCancel: _handleTouchUp,
        onPointerSignal: _handlePointerSignal,
        onPointerPanZoomStart: _handlePanZoomStart,
        onPointerPanZoomUpdate: _handlePanZoomUpdate,
        child: MouseRegion(
          onHover: _handleHover,
          onExit: (_) => setState(() {
            _hoveredConnectionId = null;
            _hoveredPort = null;
            _hoveredWaypoint = null;
          }),
          cursor: switch (_canvasGesture) {
            _CanvasGesture.pan => SystemMouseCursors.grabbing,
            _CanvasGesture.waypoint => SystemMouseCursors.grabbing,
            _ when _hoveredPort != null => SystemMouseCursors.precise,
            _ when _hoveredWaypoint != null => SystemMouseCursors.grab,
            _ => MouseCursor.defer,
          },
          child: ClipRect(
            child: Stack(
              key: _canvasKey,
              fit: StackFit.expand,
              children: <Widget>[
                RepaintBoundary(
                  child: CustomPaint(
                    painter: GridPainter(
                      viewport: viewport,
                      theme: theme,
                      shader: _gridShader,
                    ),
                    size: size,
                  ),
                ),
                RepaintBoundary(
                  child: CustomPaint(
                    painter: ConnectionsPainter(
                      layout: _connections,
                      graph: _controller.graph,
                      revision: _controller.revision,
                      viewport: viewport,
                      theme: theme,
                      selectedIds: _controller.selection.connectionIds,
                      selectionRevision: _controller.selection.revision,
                      hoveredId: _hoveredConnectionId,
                      hoveredWaypoint: _hoveredWaypoint,
                      labelStyle: _labelStyle(),
                      definitions: _controller.definitions,
                      appearance: widget.connectionAppearance,
                      repaint: widget.connectionAppearanceRepaint,
                    ),
                    size: size,
                  ),
                ),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: _handleCanvasTapUp,
                  onSecondaryTapUp: (details) => _handleSecondaryTap(
                    details.globalPosition,
                    onNode: _sketchedNodeAt(_toScene(details.globalPosition)),
                  ),
                  onScaleStart: _handleScaleStart,
                  onScaleUpdate: _handleScaleUpdate,
                  onScaleEnd: _handleScaleEnd,
                ),
                _buildNodeLayer(
                  size,
                  viewport,
                  theme,
                  drawn,
                  groups,
                  _chooseSketched(drawn, viewport.scale),
                ),
                // Above the nodes: a handle sits on its node's border and has
                // to read over its own card and over any card beneath it. A
                // card painted over the node covers its handles too — they
                // are clipped out of it here and `layout.portAt` will not
                // pick them through it, or a lower node's dots float over
                // the card on top and steal its presses (#29).
                RepaintBoundary(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: PortsPainter(
                        nodes: drawn,
                        // Anchors, not boxes: a stretched card keeps its
                        // handles on its rows.
                        sizeOf: _controller.layout.anchorSizeOf,
                        connectedPorts: connected,
                        viewport: viewport,
                        theme: theme,
                        revision: _controller.revision,
                        selectionRevision: _controller.selection.revision,
                        // As far as a hovered handle grows, so a card that
                        // only reaches its swollen edge still cuts it.
                        coversOf: (node) => _controller.layout.coversOf(
                          node,
                          reach: theme.portRadius * 1.3,
                        ),
                        hovered: _hoveredPort,
                        highlighted: _pendingTarget,
                        // Handles draw above the whole node layer, scrim
                        // included, so a dimmed card would otherwise keep a
                        // row of bright dots floating over the wash.
                        lifted: _controller.emphasis.lifted,
                        appearanceOf: widget.portAppearance,
                      ),
                      size: size,
                    ),
                  ),
                ),
                IgnorePointer(
                  child: CustomPaint(
                    painter: OverlayPainter(
                      viewport: viewport,
                      theme: theme,
                      pending: _pending,
                      marquee: _marquee,
                    ),
                    size: size,
                  ),
                ),
                // Above the nodes and below the menu host, and pointerless:
                // a label that could be hovered would chase the pointer off
                // the handle that summoned it.
                if (_portTooltip(viewport) case final _PortTip tip)
                  Positioned(
                    left: tip.at.dx,
                    top: tip.at.dy,
                    child: FractionalTranslation(
                      // Centred over the handle and clear of it, so it never
                      // covers the thing being pointed at.
                      translation: const Offset(-0.5, -1.25),
                      child: IgnorePointer(child: _PortTooltip(text: tip.text)),
                    ),
                  ),
                // Last, so its zero-sized anchor sits above the layers the
                // menu opens over. The menu itself renders in an overlay.
                NodeEditorMenuHost(
                  key: _menuHostKey,
                  controller: _menuController,
                  onClosed: _handleMenuClosed,
                ),
                // After the menu host, because a Stack hit-tests back to
                // front and the panel wants its presses. Costs nothing to be
                // last: that host is a zero-sized anchor whose menu renders in
                // the route overlay, above every layer regardless of order.
                if (widget.minimap case final MinimapConfig minimap)
                  _minimapSlot.build(this, minimap, size),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The node layer is a single scaled [Stack] whose local coordinates *are*
  /// scene coordinates for the visible region.
  ///
  /// Sizing it to the visible scene rect (rather than to the viewport) matters:
  /// a box only delivers pointer events within its own bounds, so a
  /// viewport-sized stack would leave panned-to nodes visible but dead.
  Widget _buildNodeLayer(
    Size size,
    ViewportTransform viewport,
    NodeEditorTheme theme,
    List<GraphNode> drawn,
    List<(NodeGroup, Rect)> groups,
    Set<String> sketched,
  ) {
    final origin = viewport.visibleSceneRect(size).topLeft;
    final generation = ++_slotGeneration;
    // Free here: the map is memoised on the connection map's identity, and
    // the port painter has already asked for it this frame.
    final connected = _connectedPorts();

    // A frame paints immediately below the lowest of its own members, and no
    // lower: it has to sit under the nodes it holds without sinking beneath
    // whatever else the canvas has stacked underneath them.
    final rank = <String, int>{
      for (final (index, node) in drawn.indexed) node.id: index,
    };
    final under = <int, List<(NodeGroup, Rect)>>{};
    for (final entry in groups) {
      int? lowest;
      for (final id in entry.$1.nodeIds) {
        final index = rank[id];
        if (index != null && (lowest == null || index < lowest)) lowest = index;
      }
      // No member drawn at all means the frame is only visible because it
      // reaches past them — nothing of its own is on screen to be above.
      (under[lowest ?? 0] ??= <(NodeGroup, Rect)>[]).add(entry);
    }

    // Where the focus scrim goes: immediately below the first lifted node, so
    // everything under it is washed and everything from there up stands clear.
    // Before that index's group bucket rather than after, so a frame whose
    // lowest member is lifted rises with it — groups are not emphasised
    // individually, and a frame left behind its own contents reads as a bug.
    final lifted = _controller.emphasis.lifted;
    final focusAt = lifted.isEmpty
        ? -1
        : drawn.indexWhere((node) => lifted.contains(node.id));

    Widget emphasisLayer() => Positioned.fill(
      child: IgnorePointer(
        child: CustomPaint(
          painter: EmphasisPainter(
            emphasis: _controller.emphasis.value,
            emphasisRevision: _controller.emphasis.revision,
            lifted: drawn.sublist(focusAt),
            sizeOf: _controller.layout.sizeOf,
            connections: _connections,
            origin: origin,
            scale: viewport.scale,
            theme: theme,
            revision: _controller.revision,
            graph: _controller.graph,
            appearance: widget.connectionAppearance,
            repaint: widget.connectionAppearanceRepaint,
          ),
        ),
      ),
    );

    Widget groupLayer(NodeGroup group, Rect frame) => Positioned(
      key: ValueKey<String>('group:${group.id}'),
      left: frame.left - origin.dx,
      top: frame.top - origin.dy,
      width: frame.width,
      height: frame.height,
      child: GroupView(
        group: group,
        theme: theme,
        isSelected: _controller.selection.containsGroup(group.id),
        onTap: (additive) => _handleGroupTap(group, additive),
        onSecondaryTap: (at) => _handleGroupSecondaryTap(group, at),
        onRename: () => _renameGroup(group),
        onColorPicked: (color) => _controller.setGroupColor(group.id, color),
        onDragStart: (at, additive) =>
            _handleGroupDragStart(group, at, additive),
        onDragUpdate: _handleNodeDragUpdate,
        onDragEnd: _handleNodeDragEnd,
      ),
    );

    Widget nodeLayer(GraphNode node) {
      final slot = _slots.putIfAbsent(node.id, () => _NodeSlot(this, node.id));
      slot.generation = generation;
      return Positioned(
        // The key belongs on the Stack's direct child. Paint order
        // reorders this list whenever the selection changes, and an
        // unkeyed Positioned would be matched by slot — rebuilding
        // the node beneath it from scratch, destroying its state and
        // cancelling any gesture it was in the middle of.
        key: slot.key,
        left: node.position.dx - origin.dx,
        top: node.position.dy - origin.dy,
        child: slot.build(node, theme, connected[node.id] ?? _noPorts),
      );
    }

    // Built nodes their sketch is dithered in over, short of the switch —
    // see `NodeSketches.dither`. Never one in the middle of a gesture: it is
    // being looked at too closely to be turning into bars.
    final coverage = _sketchCoverage(viewport.scale);
    final dithered = <String>{};
    if (coverage > 0) {
      final config = widget.sketches!;
      for (final node in drawn) {
        if (sketched.contains(node.id) ||
            _draggingNodeIds.contains(node.id) ||
            _resize?.id == node.id) {
          continue;
        }
        if (_sketches.isReady(
          node,
          _controller.layout.sizeOf(node),
          _sketcherFor(node, config),
        )) {
          dithered.add(node.id);
        }
      }
    }

    Widget sketchLayer(List<GraphNode> nodes, String name, double coverage) =>
        Positioned.fill(
          key: ValueKey<String>('sketches:$name'),
          // A painter with no child claims every press inside it; the
          // canvas underneath is what answers a press on a sketch.
          child: IgnorePointer(
            child: CustomPaint(
              painter: SketchPainter(
                nodes: nodes,
                sketchOf: _sketchOfNode,
                origin: origin,
                scale: viewport.scale,
                theme: theme,
                revision: _controller.revision,
                selectionRevision: _controller.selection.revision,
                selected: _controller.selection.nodeIds,
                target: _pendingTarget?.nodeId,
                coverage: coverage,
                devicePixelRatio: _devicePixelRatio,
              ),
            ),
          ),
        );

    final children = <Widget>[];
    if (sketched.isEmpty && dithered.isEmpty) {
      for (var index = 0; index <= drawn.length; index++) {
        if (index == focusAt) children.add(emphasisLayer());
        for (final (group, frame)
            in under[index] ?? const <(NodeGroup, Rect)>[]) {
          children.add(groupLayer(group, frame));
        }
        if (index == drawn.length) break;
        children.add(nodeLayer(drawn[index]));
      }
    } else {
      // Frames first and all together: a sketch is one layer for every node
      // it draws, so there is no slot between two of them to put a frame in,
      // and a frame painted over the sketches would hide its own members.
      for (final entry in groups) {
        children.add(groupLayer(entry.$1, entry.$2));
      }
      // Below the scrim and above it, each band its sketches, then the nodes
      // still built over them, then the dither over those.
      void band(List<GraphNode> nodes, String name) {
        final painted = <GraphNode>[
          for (final node in nodes)
            if (sketched.contains(node.id)) node,
        ];
        if (painted.isNotEmpty) children.add(sketchLayer(painted, name, 1));
        for (final node in nodes) {
          if (!sketched.contains(node.id)) children.add(nodeLayer(node));
        }
        final over = <GraphNode>[
          for (final node in nodes)
            if (dithered.contains(node.id)) node,
        ];
        if (over.isNotEmpty) {
          children.add(sketchLayer(over, '$name:dither', coverage));
        }
      }

      if (focusAt < 0) {
        band(drawn, 'all');
      } else {
        band(drawn.sublist(0, focusAt), 'below');
        children.add(emphasisLayer());
        band(drawn.sublist(focusAt), 'lifted');
      }
    }
    _slots.removeWhere((_, slot) => slot.generation != generation);
    if (drawn.isNotEmpty) _nodesMounted = true;

    final visible = viewport.visibleSceneRect(size);
    return ClipRect(
      child: OverflowBox(
        alignment: Alignment.topLeft,
        maxWidth: double.infinity,
        maxHeight: double.infinity,
        child: Transform.scale(
          scale: viewport.scale,
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: visible.width,
            height: visible.height,
            child: Stack(clipBehavior: Clip.none, children: children),
          ),
        ),
      ),
    );
  }

  // ----------------------------------------------------------- sketches

  /// The function a node is sketched by: the host's, or the notes' own.
  NodeSketcher _sketcherFor(GraphNode node, NodeSketches config) {
    if (!NodeComment.isComment(node)) return config.sketch;
    final background = _theme.background;
    if (_commentSketcherBackground != background) {
      _commentSketcherBackground = background;
      _commentSketcher = (node, size) => commentSketch(node, size, background);
    }
    return _commentSketcher!;
  }

  /// Handed to every [SketchPainter], so it is torn off once: the painter
  /// compares it by identity to decide whether to repaint.
  late final ResolvedSketch Function(GraphNode node) _sketchOfNode = _sketchOf;

  ResolvedSketch _sketchOf(GraphNode node) => _sketches.resolve(
    node,
    _controller.layout.sizeOf(node),
    _sketcherFor(node, widget.sketches!),
  );

  /// Which of [drawn] are sketched this frame, rather than built.
  ///
  /// Moves the switch first, with its hysteresis. Past it, every node whose
  /// sketch is ready is sketched; one still waiting stays built rather than
  /// disappearing for a frame. Short of it, sketches are laid out ahead of
  /// time from [_sketchPrewarm] times the threshold down, so a zoom heading
  /// out finds them ready, and a crowd of nodes arriving at once is built a
  /// few a frame with its sketches standing in — see [_deferredMounts].
  Set<String> _chooseSketched(List<GraphNode> drawn, double scale) {
    final config = widget.sketches;
    if (config == null) {
      _sketching = false;
      return const <String>{};
    }
    if (_sketching
        ? scale > config.below + _sketchHysteresis
        : scale < config.below - _sketchHysteresis) {
      _sketching = !_sketching;
    }
    _sketches.prune(_controller.graph.nodes);
    final clock = Stopwatch()..start();

    if (!_sketching) {
      if (scale <
          math.max(
            config.below * _sketchPrewarm,
            config.below + config.dither,
          )) {
        var waiting = false;
        for (final node in drawn) {
          if (!_readySketch(node, config, clock)) waiting = true;
        }
        if (waiting) _scheduleSketchFrame();
      }
      return _deferredMounts(drawn, config, clock);
    }

    final pinned = _pinnedNodeIds();
    final chosen = <String>{};
    var waiting = false;
    for (final node in drawn) {
      if (pinned.contains(node.id)) continue;
      if (_readySketch(node, config, clock)) {
        chosen.add(node.id);
      } else {
        waiting = true;
      }
    }
    if (waiting) _scheduleSketchFrame();
    return chosen;
  }

  /// How much of each built node's sketch is drawn over it at [scale]:
  /// nothing above the dither range, all of it where the nodes stop being
  /// built — `below` less the hysteresis — and evenly between.
  ///
  /// Past the switch it is 0, because then the sketches are drawn whole and
  /// nothing is built under them to dither over.
  double _sketchCoverage(double scale) {
    final config = widget.sketches;
    if (config == null || config.dither <= 0 || _sketching) return 0;
    final top = config.below + config.dither;
    final bottom = config.below - _sketchHysteresis;
    return ((top - scale) / (top - bottom)).clamp(0.0, 1.0);
  }

  double get _devicePixelRatio =>
      MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;

  /// Whether [node]'s sketch is ready, laying it out first if [clock] is
  /// still inside [_sketchBudget].
  bool _readySketch(GraphNode node, NodeSketches config, Stopwatch clock) {
    final size = _controller.layout.sizeOf(node);
    final sketcher = _sketcherFor(node, config);
    if (_sketches.isReady(node, size, sketcher)) return true;
    if (clock.elapsed >= _sketchBudget) return false;
    _sketches.resolve(node, size, sketcher);
    return true;
  }

  /// The nodes about to be built that wait a frame or more, drawn as their
  /// sketches meanwhile.
  ///
  /// Up to [NodeSketches.mountsPerFrame] new nodes are built a frame, the
  /// nearest the middle of the view first, and the rest wait their turn as
  /// sketches — which line up with the card they stand for, so what the eye
  /// sees is text arriving rather than cards appearing. A node with no
  /// sketch ready and no budget left to lay one out is built at once:
  /// waiting would mean drawing nothing there at all.
  ///
  /// Not on the first build of a document, which has no sketches yet and no
  /// cards to keep: it is built whole, as it always was.
  Set<String> _deferredMounts(
    List<GraphNode> drawn,
    NodeSketches config,
    Stopwatch clock,
  ) {
    if (!_nodesMounted) return const <String>{};
    final fresh = <GraphNode>[
      for (final node in drawn)
        if (!_slots.containsKey(node.id)) node,
    ];
    if (fresh.length <= config.mountsPerFrame) return const <String>{};

    final centre = _viewport.visibleSceneRect(_viewportSize).center;
    final layout = _controller.layout;
    double distance(GraphNode node) =>
        (node.position + layout.sizeOf(node).center(Offset.zero) - centre)
            .distanceSquared;
    fresh.sort((a, b) => distance(a).compareTo(distance(b)));

    final deferred = <String>{};
    for (final node in fresh.skip(config.mountsPerFrame)) {
      if (_readySketch(node, config, clock)) deferred.add(node.id);
    }
    if (deferred.isNotEmpty) _scheduleSketchFrame();
    return deferred;
  }

  /// Another frame for the sketches this one ran out of time for. Nothing
  /// else would ask for one: a zoom that has stopped produces no frames.
  void _scheduleSketchFrame() {
    if (_sketchFramePending) return;
    _sketchFramePending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _sketchFramePending = false;
      if (mounted) setState(() {});
    });
  }

  /// Nodes that stay built at any zoom: unmounting one would end the drag or
  /// the resize it is in the middle of, or throw away a half-typed field.
  Set<String> _pinnedNodeIds() => <String>{
    ..._draggingNodeIds,
    if (_resize?.id case final String id) id,
    if (_focusedNodeId() case final String id) id,
  };

  /// The node whose body holds the keyboard focus, if one does.
  String? _focusedNodeId() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null || !context.mounted) return null;
    return context.findAncestorWidgetOfExactType<NodeView>()?.node.id;
  }

  /// The node under [scenePoint] if it is drawn as a sketch: it has no widget
  /// to catch a press, so the canvas acts for it.
  GraphNode? _sketchedNodeAt(Offset scenePoint) {
    if (widget.sketches == null) return null;
    final node = _nodeAt(scenePoint);
    if (node == null || _slots.containsKey(node.id)) return null;
    return node;
  }

  /// Which ports currently have a wire on them, for every node at once.
  ///
  /// Read by two layers: [PortsPainter], to fill a handle that has something
  /// on it, and [_NodeSlot], so a host's body can draw itself differently for
  /// a port a wire already answers. The second is why the identity discipline
  /// below is load-bearing rather than a tidiness — a body is an arbitrary
  /// subtree and rebuilding every one of them per wire is the thing this
  /// whole layer exists to avoid.
  ///
  /// Asking per node per frame walked that node's connections and allocated a
  /// fresh set every time — and a fresh set is never identical to the last
  /// one, which alone would defeat the reuse [_NodeSlot] depends on.
  ///
  /// Keyed on the connection map rather than on the revision, because moving a
  /// node bumps the revision while leaving that map untouched: keying on the
  /// revision would hand out fresh sets on every frame of a drag, which is
  /// precisely the case this exists for.
  Map<String, Set<String>> _connectedPorts() {
    final connections = _controller.graph.connections;
    if (identical(_connectedPortsSource, connections)) {
      return _connectedPortsCache;
    }
    _connectedPortsSource = connections;
    final previous = _connectedPortsCache;
    final map = <String, Set<String>>{};
    for (final connection in connections.values) {
      (map[connection.from.nodeId] ??= <String>{}).add(connection.from.portId);
      (map[connection.to.nodeId] ??= <String>{}).add(connection.to.portId);
    }
    // Hand back the *previous* set wherever a node's wiring did not actually
    // change. Drawing one wire rewrites this map, and a fresh set for every
    // node would then rebuild every node on screen to say the same thing.
    for (final id in map.keys) {
      final before = previous[id];
      final now = map[id]!;
      if (before != null &&
          before.length == now.length &&
          before.containsAll(now)) {
        map[id] = before;
      }
    }
    return _connectedPortsCache = map;
  }
}

/// Handed to a node with nothing wired to it: one instance, so a node that
/// stays unwired compares identical frame after frame.
const Set<String> _noPorts = <String>{};

/// One node's widget and the callbacks that drive it, kept across rebuilds.
///
/// Anything on the controller changing rebuilds the whole canvas: a pan, a
/// selection, one node moving. Handing back the *same* [NodeView] instance for
/// a node none of that touched makes `Element.updateChild` short-circuit, so
/// the host's body — an arbitrarily expensive subtree, possibly with text
/// fields in it — is left alone. That only works if the callbacks are stable
/// too, which is the other half of what this holds: a closure rebuilt per
/// frame would make every node look changed.
class _NodeSlot {
  _NodeSlot(this._editor, this.nodeId) : key = ValueKey<String>(nodeId);

  final NodeEditorState _editor;
  final String nodeId;
  final ValueKey<String> key;

  /// Build pass this slot was last used in. Slots whose node scrolled out of
  /// the cull rect are dropped rather than accumulating for the session.
  int generation = -1;

  // The inputs the cached view was built from.
  GraphNode? _node;
  NodeEditorTheme? _theme;
  bool _selected = false;
  bool _dragging = false;
  bool _connectionTarget = false;
  Set<String>? _connected;
  NodeWidgetBuilder? _builder;
  bool _hasDoubleTap = false;
  bool _hasSecondaryTap = false;
  Widget? _view;

  /// Looked up when a gesture fires rather than captured, so a stale node
  /// cannot be handed to the host after the graph moved on.
  GraphNode? get _liveNode => _editor._controller.graph.nodes[nodeId];

  void _onContentSized(Size size) =>
      _editor._controller.layout.reportMeasuredSize(nodeId, size);

  void _onTap(bool additive) {
    final node = _liveNode;
    if (node != null) _editor._handleNodeTap(node, additive);
  }

  void _onDoubleTap() {
    final node = _liveNode;
    if (node != null) _editor.widget.onNodeDoubleTap?.call(node);
  }

  void _onSecondaryTap(Offset globalPosition) {
    final node = _liveNode;
    // A handle painted on this node's border is inside its gesture area, so
    // this recogniser wins the press for it too — the same question
    // `_handleNodeDragStart` has to ask before assuming a drag meant the node.
    if (node != null) {
      _editor._handleSecondaryTap(globalPosition, onNode: node);
    }
  }

  void _onDragStart(Offset globalPosition, bool additive) {
    final node = _liveNode;
    if (node != null) {
      _editor._handleNodeDragStart(node, globalPosition, additive);
    }
  }

  void _onResizeStart(Offset globalPosition) {
    final node = _liveNode;
    if (node != null) _editor._handleNodeResizeStart(node, globalPosition);
  }

  Widget build(GraphNode node, NodeEditorTheme theme, Set<String> connected) {
    final editor = _editor;
    final selected = editor._controller.selection.containsNode(nodeId);
    final dragging = editor._draggingNodeIds.contains(nodeId);
    final isTarget = editor._pendingTarget?.nodeId == nodeId;
    // A note is the editor's own to draw. The host's builder never sees one,
    // so a host neither has to know the type exists nor can be handed a node
    // it has no case for.
    final builder = NodeComment.isComment(node)
        ? editor._commentBuilder
        : editor.widget.nodeBuilder;
    final hasDoubleTap = editor.widget.onNodeDoubleTap != null;
    // Menus mean the node always wants the press: without a handler the
    // detector stays opaque and swallows the click instead of letting the
    // canvas see it.
    final hasSecondaryTap =
        editor.widget.onNodeSecondaryTap != null ||
        editor.widget.contextMenus != null;

    final cached = _view;
    if (cached != null &&
        identical(_node, node) &&
        identical(_theme, theme) &&
        identical(_builder, builder) &&
        _selected == selected &&
        _dragging == dragging &&
        _connectionTarget == isTarget &&
        // By identity, which is exactly what `_connectedPorts` goes to the
        // trouble of preserving: contents-equality here would be a set walk
        // per node per frame, and a fresh set per node would rebuild the
        // whole canvas every time one wire was drawn.
        identical(_connected, connected) &&
        _hasDoubleTap == hasDoubleTap &&
        _hasSecondaryTap == hasSecondaryTap) {
      return cached;
    }

    _node = node;
    _theme = theme;
    _selected = selected;
    _dragging = dragging;
    _connectionTarget = isTarget;
    _connected = connected;
    _builder = builder;
    _hasDoubleTap = hasDoubleTap;
    _hasSecondaryTap = hasSecondaryTap;

    return _view = RepaintBoundary(
      child: NodeView(
        node: node,
        theme: theme,
        builder: builder,
        isSelected: selected,
        isDragging: dragging,
        isConnectionTarget: isTarget,
        connectedPorts: connected,
        onContentSized: _onContentSized,
        onTap: _onTap,
        onDoubleTap: hasDoubleTap ? _onDoubleTap : null,
        onSecondaryTap: hasSecondaryTap ? _onSecondaryTap : null,
        onDragStart: _onDragStart,
        onDragUpdate: _editor._handleNodeDragUpdate,
        onDragEnd: _editor._handleNodeDragEnd,
        // A fact about the kind of node, read off the registry: the slot's
        // cache already keys on the node, and the registry does not change
        // under a controller.
        resizable:
            editor._controller.definitions[node.type]?.resizable ?? false,
        onResizeStart: _onResizeStart,
        onResizeUpdate: _editor._handleNodeResizeUpdate,
        onResizeEnd: _editor._handleNodeResizeEnd,
      ),
    );
  }
}

/// Caches the minimap panel's widget instance, exactly as [_NodeSlot] caches a
/// node's and for the same reason.
///
/// The editor rebuilds its whole canvas on every controller notification —
/// which includes every camera tick. Handing back the *identical*
/// [MinimapPanel] makes `Element.updateChild` short-circuit, so the panel's
/// chrome is not rebuilt while you scroll. The map still repaints: its painter
/// takes a `repaint` listenable, which is the other half of the arrangement.
class _MinimapSlot {
  MinimapConfig? _config;
  MinimapController? _minimap;
  NodeEditorTheme? _theme;
  Size? _viewportSize;
  Widget? _view;

  Widget? get view => _view;

  Widget build(NodeEditorState editor, MinimapConfig config, Size viewport) {
    final minimap = editor._minimap;
    final theme = editor._theme;

    final cached = _view;
    if (cached != null &&
        _config == config &&
        identical(_minimap, minimap) &&
        identical(_theme, theme) &&
        _viewportSize == viewport) {
      return cached;
    }

    _config = config;
    _minimap = minimap;
    _theme = theme;
    _viewportSize = viewport;

    return _view = MinimapPanel(
      key: const ValueKey<String>('minimap'),
      controller: editor._controller,
      minimap: minimap,
      config: config,
      theme: theme,
      connections: editor._connections,
      viewportSize: viewport,
      // The held tear-off, never a closure read per build.
      onMenuClosed: editor._requestCanvasFocus,
      onRectChanged: editor._setMinimapRect,
    );
  }
}

/// Where a port's label goes and what it says.
class _PortTip {
  const _PortTip(this.at, this.text);

  final Offset at;
  final String text;
}

/// A port's label: the house shape of a tooltip, drawn by the package rather
/// than by Material's [Tooltip].
///
/// Material's wants a widget to wrap and a pointer of its own, and a handle is
/// neither — it is painted on a canvas with no element behind it, and its
/// hover is already known one layer up. So this is the label alone, placed by
/// the caller.
class _PortTooltip extends StatelessWidget {
  const _PortTooltip({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      type: MaterialType.transparency,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: theme.colorScheme.inverseSurface,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          text,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onInverseSurface,
          ),
        ),
      ),
    );
  }
}
