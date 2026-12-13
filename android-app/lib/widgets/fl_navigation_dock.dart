import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/flclash_theme.dart';
import 'elastic_motion.dart';
import 'liquid_glass.dart';

class FlDockDestination {
  final String label;
  final IconData icon;
  final IconData selectedIcon;

  const FlDockDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });
}

/// Propagates the floating dock's vertical clearance down to scrollable pages
/// so content scrolls smoothly UNDER the floating Liquid Glass dock.
class FlDockInsetScope extends InheritedWidget {
  final double bottomInset;

  const FlDockInsetScope({
    super.key,
    required this.bottomInset,
    required super.child,
  });

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FlDockInsetScope>()?.bottomInset ?? 0.0;

  @override
  bool updateShouldNotify(FlDockInsetScope oldWidget) =>
      bottomInset != oldWidget.bottomInset;
}

/// FlClash v0.9.5 / iOS 27 Floating Liquid Glass Pill Dock:
/// - Floats above scrolling content with real GLSL optical refraction (`LiquidGlassStyle.pill`)
/// - Draggable & flickable spring-physics liquid droplet lens with jelly squash-and-stretch
/// - Dual-pass clipped magnification + primary color sweep under the moving glass lens
/// - Haptic feedback on every crossed tab
class FlNavigationDock extends StatefulWidget {
  final List<FlDockDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  const FlNavigationDock({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  static const double barHeight = 62.0;
  static const double edgeMargin = 20.0;

  static double bottomClearance(BuildContext context) {
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    return barHeight + math.max(16.0, safeBottom) + 18.0;
  }

  @override
  State<FlNavigationDock> createState() => _FlNavigationDockState();
}

class _FlNavigationDockState extends State<FlNavigationDock>
    with TickerProviderStateMixin {
  static const Object _dockGroup = Object();

  static final _travelSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 420),
    bounce: 0.16,
  );
  static final _followSpring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 960,
    ratio: 0.88,
  );
  static final _liftSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 240),
  );
  static final _jellySpring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 115,
    ratio: 0.42,
  );
  static final _settleSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 460),
    bounce: 0.28,
  );

  late final SpringDriver _pos;
  late final SpringDriver _lift;
  late final SpringDriver _jelly;
  late final SpringDriver _overdrag;

  static const double _tapSlop = 10.0;

  VelocityTracker? _velocityTracker;
  int? _activePointer;
  Offset? _downLocalPosition;
  bool _dragging = false;
  bool _movedBeyondTapSlop = false;
  int _lastHapticIndex = 0;
  double _innerWidth = 320;
  double _lastVelocity = 0;

  @override
  void initState() {
    super.initState();
    _lastHapticIndex = widget.selectedIndex;
    _pos = SpringDriver(this, widget.selectedIndex.toDouble())..addListener(_onPosTick);
    _lift = SpringDriver(this, 0);
    _jelly = SpringDriver(this, 0);
    _overdrag = SpringDriver(this, 0);
  }

  @override
  void didUpdateWidget(FlNavigationDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex && !_dragging) {
      _lastHapticIndex = widget.selectedIndex;
      _pos.springTo(widget.selectedIndex.toDouble(), _travelSpring);
    }
  }

  void _onPosTick() {
    final v = _pos.velocity;
    final accel = v - _lastVelocity;
    _lastVelocity = v;
    final speedStretch = (v.abs() * 0.022).clamp(0.0, 0.18);
    final brakeSquash = accel * v < 0 ? -(accel.abs() * 0.015).clamp(0.0, 0.08) : 0.0;
    final targetJelly = _dragging || _pos.isAnimating ? (speedStretch + brakeSquash) : 0.0;
    if ((targetJelly - _jelly.target).abs() > 0.01) {
      _jelly.springTo(targetJelly, _jellySpring);
    }
  }

  double _dxToIndexPos(double localDx) {
    final count = widget.destinations.length;
    if (count <= 1 || _innerWidth <= 0) return 0;
    final cell = _innerWidth / count;
    return ((localDx - 4.0 - cell / 2) / cell);
  }

  int _dxToSlotIndex(double localDx) {
    final count = widget.destinations.length;
    if (count <= 1 || _innerWidth <= 0) return 0;
    final cell = _innerWidth / count;
    return ((localDx - 4.0) / cell).floor().clamp(0, count - 1);
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointer != null) return;
    _activePointer = event.pointer;
    _downLocalPosition = event.localPosition;
    _dragging = true;
    _movedBeyondTapSlop = false;
    _velocityTracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.localPosition);
    _lift.springTo(1.0, _liftSpring);

    final raw = _dxToIndexPos(event.localPosition.dx);
    final maxIdx = (widget.destinations.length - 1).toDouble();
    final clamped = raw.clamp(0.0, maxIdx);
    _pos.springTo(clamped, _followSpring);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_dragging || event.pointer != _activePointer) return;
    _velocityTracker?.addPosition(event.timeStamp, event.localPosition);
    if (!_movedBeyondTapSlop &&
        _downLocalPosition != null &&
        (event.localPosition - _downLocalPosition!).distance > _tapSlop) {
      _movedBeyondTapSlop = true;
    }
    final count = widget.destinations.length;
    final maxIdx = (count - 1).toDouble();
    final raw = _dxToIndexPos(event.localPosition.dx);

    if (raw < 0) {
      _pos.springTo(0, _followSpring);
      _overdrag.springTo(rubberBand(raw, 0.24), _followSpring);
    } else if (raw > maxIdx) {
      _pos.springTo(maxIdx, _followSpring);
      _overdrag.springTo(rubberBand(raw - maxIdx, 0.24), _followSpring);
    } else {
      _overdrag.springTo(0, _followSpring);
      _pos.springTo(raw, _followSpring);
    }

    final hovered = _dxToSlotIndex(event.localPosition.dx);
    if (hovered != _lastHapticIndex) {
      _lastHapticIndex = hovered;
      HapticFeedback.selectionClick();
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (!_dragging || event.pointer != _activePointer) return;
    final wasDrag = _movedBeyondTapSlop;
    _activePointer = null;
    _downLocalPosition = null;
    _dragging = false;
    _movedBeyondTapSlop = false;
    final count = widget.destinations.length;
    final cell = math.max(_innerWidth / count, 1.0);
    final vx = _velocityTracker?.getVelocity().pixelsPerSecond.dx ?? 0.0;
    _velocityTracker = null;

    final double normVx;
    final int targetIdx;
    if (!wasDrag) {
      // Tap: resolve directly from release coordinate instead of lagging spring _pos.value
      normVx = 0.0;
      targetIdx = _dxToSlotIndex(event.localPosition.dx);
    } else {
      // Drag / flick: project from the pointer's actual index position rather than lagging _pos.value
      normVx = (vx / cell).clamp(-8.0, 8.0);
      final fingerPos = _dxToIndexPos(event.localPosition.dx)
          .clamp(0.0, (count - 1).toDouble());
      final projected = fingerPos + (normVx.abs() > 1.2 ? normVx * 0.08 : 0.0);
      targetIdx = projected.round().clamp(0, count - 1);
    }

    _lastHapticIndex = targetIdx;
    _lift.springTo(0.0, _settleSpring);
    _overdrag.springTo(0.0, _settleSpring);
    _jelly.springTo(0.0, _jellySpring);
    _pos.springTo(targetIdx.toDouble(), _travelSpring, initialVelocity: normVx);

    if (targetIdx != widget.selectedIndex) {
      HapticFeedback.selectionClick();
      widget.onSelected(targetIdx);
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (!_dragging || event.pointer != _activePointer) return;
    _activePointer = null;
    _downLocalPosition = null;
    _dragging = false;
    _movedBeyondTapSlop = false;
    _velocityTracker = null;
    _lift.springTo(0.0, _settleSpring);
    _overdrag.springTo(0.0, _settleSpring);
    _jelly.springTo(0.0, _jellySpring);
    _pos.springTo(widget.selectedIndex.toDouble(), _travelSpring);
  }

  @override
  void dispose() {
    _pos.dispose();
    _lift.dispose();
    _jelly.dispose();
    _overdrag.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final glassOn = LiquidGlassScope.of(context);
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final bottomMargin = math.max(16.0, safeBottom);
    final count = widget.destinations.length;

    // Resting platter tint (FlClash: secondary-tinted sunk dark tone-4 or soft light tone-90 @ 86%)
    final restPlatterColor = (isDark
            ? Color.lerp(scheme.secondary, const Color(0xFF07080C), 0.88)!
            : Color.lerp(scheme.secondary, const Color(0xFFE7EBF3), 0.82)!)
        .withValues(alpha: 0.86);

    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          FlNavigationDock.edgeMargin,
          0,
          FlNavigationDock.edgeMargin,
          bottomMargin,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _onPointerDown,
            onPointerMove: _onPointerMove,
            onPointerUp: _onPointerUp,
            onPointerCancel: _onPointerCancel,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final barWidth = constraints.maxWidth;
                _innerWidth = math.max(barWidth - 8.0, 1.0);
                final cellWidth = _innerWidth / count;

                return AnimatedBuilder(
                  animation: Listenable.merge([_pos, _lift, _jelly, _overdrag]),
                  builder: (context, _) {
                    final lift = _lift.value.clamp(0.0, 1.3);
                    final jelly = _jelly.value;
                    final visualPos = _pos.value + _overdrag.value;

                    // Compute lens pill rect (expands & jelly-stretches when lifted/sliding!)
                    final baseLensW = cellWidth + 4.0;
                    final baseLensH = FlNavigationDock.barHeight - 8.0;
                    final growth = 12.0 * lift;
                    final lensW = (baseLensW + growth) * (1.0 + jelly);
                    final lensH = (baseLensH + growth * 0.72) * (1.0 - jelly * 0.7);
                    final centerX = 4.0 + cellWidth * (visualPos + 0.5);
                    final lensLeft = (centerX - lensW / 2)
                        .clamp(-6.0, barWidth - lensW + 6.0);
                    final lensTop = (FlNavigationDock.barHeight - lensH) / 2;
                    final lensRect = Rect.fromLTWH(lensLeft, lensTop, lensW, lensH);

                    // Subtle bar-wide horizontal rubber-band shift when pulling past ends
                    final dockShiftX = _overdrag.value * 14.0;
                    final dockScale = 1.0 + 0.015 * lift;

                    return Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.identity()
                        ..translateByDouble(dockShiftX, 0, 0, 1)
                        ..scaleByDouble(dockScale, dockScale, 1, 1),
                      child: SizedBox(
                        height: FlNavigationDock.barHeight,
                        width: barWidth,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            // 1. Main Floating Liquid Glass Pill Platter
                            Positioned.fill(
                              child: LiquidGlassPane(
                                style: LiquidGlassStyle.pill(scheme),
                                borderRadius: FlCorner.full,
                                shadows: FlShadows.dock(context),
                                interactiveGlow: true,
                                group: _dockGroup,
                                holdPadding: 16.0,
                                child: const SizedBox.expand(),
                              ),
                            ),

                            // 2. Resting Selection Platter (fades out into glass lens when glass is on; stays solid when glass is off)
                            if (!glassOn || lift < 0.98)
                              Positioned.fromRect(
                                rect: lensRect,
                                child: Opacity(
                                  opacity: glassOn ? (1.0 - lift).clamp(0.0, 1.0) : 1.0,
                                  child: DecoratedBox(
                                    decoration: ShapeDecoration(
                                      color: restPlatterColor,
                                      shape: FlShape.full,
                                    ),
                                  ),
                                ),
                              ),

                            // 3. Inactive / Base Icons & Labels layer (punched out behind lensRect so zero double-ghosting!)
                            Positioned.fill(
                              child: ClipPath(
                                clipper: _OutsidePillClipper(lensRect),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 4),
                                  child: _DockItemsRow(
                                    destinations: widget.destinations,
                                    color: scheme.onSurfaceVariant,
                                    filled: false,
                                  ),
                                ),
                              ),
                            ),

                            // 4. Lifted Liquid Glass Magnifying Droplet Lens (Level 1 over dock, held bounds = zero churn!)
                            if (glassOn && lift > 0.02)
                              Positioned.fromRect(
                                rect: lensRect,
                                child: LiquidGlassPane(
                                  style: LiquidGlassStyle.lens(scheme).scale(lift),
                                  borderRadius: FlCorner.full,
                                  shadows: _scaleShadows(FlShadows.lens(context), lift.clamp(0.0, 1.0)),
                                  interactiveGlow: false,
                                  holdRect: Rect.fromLTWH(
                                    -lensLeft - 20.0,
                                    -lensTop - 20.0,
                                    barWidth + 40.0,
                                    FlNavigationDock.barHeight + 40.0,
                                  ),
                                  child: const SizedBox.expand(),
                                ),
                              ),

                            // 5. Dual-pass Clipped Primary + Magnified Icons/Labels strictly inside moving pill!
                            Positioned.fill(
                              child: ClipPath(
                                clipper: _PillRectClipper(lensRect),
                                child: Transform(
                                  alignment: Alignment(
                                    ((lensRect.center.dx / barWidth) * 2 - 1).clamp(-1.0, 1.0),
                                    0,
                                  ),
                                  transform: Matrix4.diagonal3Values(
                                    1.0 + 0.12 * lift,
                                    1.0 + 0.12 * lift,
                                    1.0,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 4),
                                    child: _DockItemsRow(
                                      destinations: widget.destinations,
                                      color: scheme.primary,
                                      filled: true,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

List<BoxShadow> _scaleShadows(List<BoxShadow> shadows, double t) {
  if (t <= 0.02 || shadows.isEmpty) return const [];
  return shadows
      .map(
        (s) => BoxShadow(
          color: s.color.withValues(alpha: s.color.a * t),
          offset: s.offset,
          blurRadius: s.blurRadius,
          spreadRadius: s.spreadRadius,
        ),
      )
      .toList();
}

class _DockItemsRow extends StatelessWidget {
  final List<FlDockDestination> destinations;
  final Color color;
  final bool filled;

  const _DockItemsRow({
    required this.destinations,
    required this.color,
    required this.filled,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: List.generate(destinations.length, (idx) {
        final d = destinations[idx];
        return Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                filled ? d.selectedIcon : d.icon,
                size: 25,
                color: color,
              ),
              const SizedBox(height: 1.5),
              Text(
                d.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.2,
                  height: 1.15,
                  fontWeight: filled ? FontWeight.w700 : FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        );
      }),
    );
  }
}

class _OutsidePillClipper extends CustomClipper<Path> {
  final Rect hole;

  const _OutsidePillClipper(this.hole);

  @override
  Path getClip(Size size) {
    final outer = Path()..addRect(Offset.zero & size);
    final inner = Path()
      ..addRRect(
        RRect.fromRectAndRadius(hole, Radius.circular(hole.shortestSide / 2)),
      );
    return Path.combine(PathOperation.difference, outer, inner);
  }

  @override
  bool shouldReclip(_OutsidePillClipper old) => old.hole != hole;
}

class _PillRectClipper extends CustomClipper<Path> {
  final Rect rect;

  const _PillRectClipper(this.rect);

  @override
  Path getClip(Size size) {
    return Path()
      ..addRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(rect.shortestSide / 2)),
      );
  }

  @override
  bool shouldReclip(_PillRectClipper old) => old.rect != rect;
}
