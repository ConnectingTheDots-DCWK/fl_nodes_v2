import 'dart:ui';

import '../model/graph_node.dart';
import '../model/node_port.dart';
import 'port_shape.dart';

/// How one port's handle is drawn, or null for the theme's look for its
/// kind. See `NodeEditor.portAppearance`.
typedef PortAppearanceResolver =
    PortAppearance? Function(GraphNode node, NodePort port);

/// How one port's handle is drawn: its shape, its size, its colour and
/// whether it is drawn at all.
///
/// Every field is optional and falls back on its own — [shape] to
/// `NodeEditorTheme.controlPortShape` or `dataPortShape` by the port's kind,
/// [radius] to `NodeEditorTheme.portRadius`, [color] to the port's own
/// `color` and then to `NodeEditorTheme.portColor`, and [visible] to true.
/// It decides only what is drawn: picking stays a radius about the anchor.
class PortAppearance {
  const PortAppearance({this.shape, this.radius, this.color, this.visible});

  /// A handle that is not drawn, for a node whose body draws its own — a
  /// dot the wires meet at, say. It is still picked where the port is, so
  /// the body is what tells the user it can be grabbed.
  static const PortAppearance hidden = PortAppearance(visible: false);

  final PortShape? shape;

  /// The drawn circumradius in scene units; every shape is built on it. The
  /// hovered handle grows from it by the same factor as the theme's.
  final double? radius;

  final Color? color;

  /// Whether the handle is drawn; null draws it.
  final bool? visible;

  @override
  bool operator ==(Object other) =>
      other is PortAppearance &&
      other.shape == shape &&
      other.radius == radius &&
      other.color == color &&
      other.visible == visible;

  @override
  int get hashCode => Object.hash(shape, radius, color, visible);
}
