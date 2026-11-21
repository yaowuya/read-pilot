import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Back fallback for Android discovery pages when the embedding delivers a
/// complete edge touch instead of a system Back. This listener never claims
/// the gesture arena; taps, lists and native navigation retain ownership.
class DiscoveryEdgeBack extends StatefulWidget {
  const DiscoveryEdgeBack({super.key, required this.child, this.onBack});

  final Widget child;

  /// Inline layers supply their own Back. A pushed book detail uses its route.
  final VoidCallback? onBack;

  @override
  State<DiscoveryEdgeBack> createState() => _DiscoveryEdgeBackState();
}

class _DiscoveryEdgeBackState extends State<DiscoveryEdgeBack> {
  static const _edge = 24.0;
  static const _distance = 64.0;
  final _touches = <int>{};
  int? _tracking;
  late Offset _origin;
  late bool _fromLeft;
  ModalRoute<dynamic>? _route;

  void _down(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.touch) return;
    _touches.add(e.pointer);
    _tracking = null;
    if (_touches.length != 1) return;
    // Global positions are view-relative, not relative to a tablet's content
    // pane. A pane boundary is not an Android screen edge.
    final width = MediaQuery.sizeOf(context).width;
    final x = e.position.dx;
    if (x > _edge && x < width - _edge) return;
    final reserved = MediaQuery.systemGestureInsetsOf(context);
    if (x < reserved.left || x > width - reserved.right) return;
    _route = ModalRoute.of(context);
    if (_route?.isCurrent != true) return;
    _fromLeft = x <= _edge;
    _origin = e.position;
    _tracking = e.pointer;
  }

  double _inward(Offset delta) => _fromLeft ? delta.dx : -delta.dx;

  void _move(PointerMoveEvent e) {
    if (e.pointer != _tracking) return;
    final delta = e.position - _origin;
    if (delta.distance >= kTouchSlop && _inward(delta) < 1.5 * delta.dy.abs()) {
      _tracking = null;
    }
  }

  void _cancel(PointerCancelEvent e) {
    _touches.remove(e.pointer);
    _tracking = null;
  }

  void _up(PointerUpEvent e) {
    _touches.remove(e.pointer);
    if (e.pointer != _tracking) return;
    _tracking = null;
    final delta = e.position - _origin;
    final inward = _inward(delta);
    if (inward < _distance || inward < 1.5 * delta.dy.abs()) return;
    final route = _route;
    if (route == null) return;
    // Native interception normally sends PointerCancel. If the engine also
    // dispatches route Back around UP, let that update/unmount the initiating
    // layer first. Never send an extra global pop to whatever is now on top.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !route.isCurrent ||
          route.navigator!.userGestureInProgress) {
        return;
      }
      if (widget.onBack case final onBack?) {
        onBack();
      } else {
        route.navigator!.maybePop();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return widget.child;
    }
    return NotificationListener<ScrollStartNotification>(
      onNotification: (notice) {
        if (notice.dragDetails != null &&
            notice.metrics.axis == Axis.horizontal) {
          _tracking = null;
        }
        return false;
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerCancel: _cancel,
        onPointerUp: _up,
        child: widget.child,
      ),
    );
  }
}
