import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/flclash_theme.dart';
import 'elastic_motion.dart';
import 'liquid_glass.dart';

/// FlClash v0.9.5 / iOS 27 physics-driven sliding pill SegmentedControl:
/// - Grabbable & flickable primary pill thumb with spring bounce + jelly stretch
/// - Dual-pass clipped label sweep so letters smoothly turn `onPrimary` right at the pill edge
class FlSegmentedControl<T> extends StatefulWidget {
  final List<(T value, String label)> items;
  final T selected;
  final ValueChanged<T> onChanged;
  final double height;

  const FlSegmentedControl({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
    this.height = 42,
  });

  @override
  State<FlSegmentedControl<T>> createState() => _FlSegmentedControlState<T>();
}

class _FlSegmentedControlState<T> extends State<FlSegmentedControl<T>>
    with TickerProviderStateMixin {
  static final _slideSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 360),
    bounce: 0.16,
  );
  static final _dragSpring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 900,
    ratio: 0.88,
  );
  static final _liftSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 200),
  );

  late final SpringDriver _pos;
  late final SpringDriver _lift;
  bool _dragging = false;
  double? _lastDragRawPos;
  int _lastIdx = 0;

  int get _selectedIndex {
    final idx = widget.items.indexWhere((e) => e.$1 == widget.selected);
    return idx < 0 ? 0 : idx;
  }

  @override
  void initState() {
    super.initState();
    _lastIdx = _selectedIndex;
    _pos = SpringDriver(this, _lastIdx.toDouble());
    _lift = SpringDriver(this, 0);
  }

  @override
  void didUpdateWidget(FlSegmentedControl<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = _selectedIndex;
    if (next != _lastIdx && !_dragging) {
      _lastIdx = next;
      _pos.springTo(next.toDouble(), _slideSpring);
    }
  }

  @override
  void dispose() {
    _pos.dispose();
    _lift.dispose();
    super.dispose();
  }

  void _selectIndex(int idx) {
    final clamped = idx.clamp(0, widget.items.length - 1);
    _lastIdx = clamped;
    _pos.springTo(clamped.toDouble(), _slideSpring);
    final val = widget.items[clamped].$1;
    if (val != widget.selected) {
      HapticFeedback.selectionClick();
      widget.onChanged(val);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final count = widget.items.length;
    if (count == 0) return const SizedBox.shrink();

    final trackColor = context.flRaisedSurfaceLevel.colorOf(scheme);

    return LayoutBuilder(
      builder: (context, constraints) {
        final totalW = constraints.maxWidth;
        final innerW = math.max(totalW - 8.0, 1.0);
        final segW = innerW / count;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) {
            final idx = ((d.localPosition.dx - 4.0) / segW).floor();
            _selectIndex(idx);
          },
          onHorizontalDragStart: (_) {
            _dragging = true;
            _lift.springTo(1.0, _liftSpring);
          },
          onHorizontalDragUpdate: (d) {
            final maxIdx = (count - 1).toDouble();
            final raw = (d.localPosition.dx - 4.0 - segW / 2) / segW;
            _lastDragRawPos = raw.clamp(0.0, maxIdx);
            final bounded = raw < 0
                ? rubberBand(raw, 0.16)
                : (raw > maxIdx ? maxIdx + rubberBand(raw - maxIdx, 0.16) : raw);
            _pos.springTo(bounded, _dragSpring);
            final hovered = raw.round().clamp(0, count - 1);
            if (hovered != _lastIdx) {
              _lastIdx = hovered;
              HapticFeedback.selectionClick();
            }
          },
          onHorizontalDragEnd: (d) {
            _dragging = false;
            _lift.springTo(0.0, _liftSpring);
            final vx = d.velocity.pixelsPerSecond.dx / math.max(segW, 1.0);
            final basePos = _lastDragRawPos ?? _pos.value;
            _lastDragRawPos = null;
            final projected = (basePos + (vx.abs() > 1.2 ? vx * 0.08 : 0.0))
                .round()
                .clamp(0, count - 1);
            _selectIndex(projected);
          },
          onHorizontalDragCancel: () {
            _dragging = false;
            _lastDragRawPos = null;
            _lift.springTo(0.0, _liftSpring);
            _pos.springTo(_selectedIndex.toDouble(), _slideSpring);
          },
          child: AnimatedBuilder(
            animation: Listenable.merge([_pos, _lift]),
            builder: (context, _) {
              final velStretch = (_pos.velocity.abs() * 0.015).clamp(0.0, 0.12);
              final lift = _lift.value;
              final pillW = (segW + 2.0 * lift) * (1.0 + velStretch);
              final pillH = (widget.height - 8.0 + 2.0 * lift) * (1.0 - velStretch * 0.55);
              final centerX = 4.0 + segW * (_pos.value + 0.5);
              final left = (centerX - pillW / 2).clamp(2.0, totalW - pillW - 2.0);
              final top = (widget.height - pillH) / 2;
              final pillRect = Rect.fromLTWH(left, top, pillW, pillH);

              return SizedBox(
                height: widget.height,
                width: totalW,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          color: trackColor,
                          shape: FlShape.full,
                        ),
                      ),
                    ),
                    // Base inactive labels
                    Positioned.fill(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Row(
                          children: widget.items
                              .map((e) => Expanded(
                                    child: Center(
                                      child: Text(
                                        e.$2,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: count >= 5 ? 12.2 : 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ))
                              .toList(),
                        ),
                      ),
                    ),
                    // Sliding solid primary pill thumb
                    Positioned.fromRect(
                      rect: pillRect,
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          color: scheme.primary,
                          shape: FlShape.full,
                          shadows: [
                            BoxShadow(
                              color: scheme.primary.withValues(alpha: 0.28),
                              blurRadius: 10,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Clipped active onPrimary labels swept seamlessly by the pill
                    Positioned.fill(
                      child: ClipPath(
                        clipper: _SegPillClipper(pillRect),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Row(
                            children: widget.items
                                .map((e) => Expanded(
                                      child: Center(
                                        child: Text(
                                          e.$2,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: count >= 5 ? 12.2 : 13.5,
                                            fontWeight: FontWeight.w700,
                                            color: scheme.onPrimary,
                                          ),
                                        ),
                                      ),
                                    ))
                                .toList(),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _SegPillClipper extends CustomClipper<Path> {
  final Rect rect;

  const _SegPillClipper(this.rect);

  @override
  Path getClip(Size size) => Path()
    ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(rect.shortestSide / 2)));

  @override
  bool shouldReclip(_SegPillClipper old) => old.rect != rect;
}

/// FlClash M3-Expressive connected button bar: outer ends stay full-pill,
/// inner corners morph smoothly from 9dp -> full-pill on selection, with ElasticPress.
class FlConnectedButtonBar<T> extends StatelessWidget {
  final List<(T value, String label)> items;
  final T selected;
  final ValueChanged<T> onChanged;
  final bool compact;

  const FlConnectedButtonBar({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final idleFill = context.flRaisedSurfaceLevel.colorOf(scheme);
    final outerRadius = compact ? 15.0 : 18.0;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(items.length, (i) {
        final item = items[i];
        final active = item.$1 == selected;
        final isFirst = i == 0;
        final isLast = i == items.length - 1;
        final outer = Radius.circular(outerRadius);
        final inner = Radius.circular(active ? outerRadius : (compact ? 7 : 8));

        final radius = BorderRadius.only(
          topLeft: isFirst ? outer : inner,
          bottomLeft: isFirst ? outer : inner,
          topRight: isLast ? outer : inner,
          bottomRight: isLast ? outer : inner,
        );

        return Padding(
          padding: EdgeInsets.only(right: isLast ? 0 : 3),
          child: ElasticPress(
            onTap: () {
              if (!active) {
                HapticFeedback.selectionClick();
                onChanged(item.$1);
              }
            },
            maxScaleBoost: 0.08,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              height: compact ? 30 : 36,
              padding: EdgeInsets.symmetric(horizontal: compact ? 11 : 14),
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: active ? scheme.primary : idleFill,
                shape: FlShape.of(radius),
              ),
              child: Text(
                item.$2,
                style: TextStyle(
                  fontSize: compact ? 11.5 : 12.5,
                  fontWeight: FontWeight.w700,
                  color: active ? scheme.onPrimary : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        );
      }),
    );
  }
}

/// FlClash / iOS 27 spring-bouncy switch with mid-flight thumb elongation and
/// clear Liquid Glass droplet swell while held.
class FlSwitch extends StatefulWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const FlSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  State<FlSwitch> createState() => _FlSwitchState();
}

class _FlSwitchState extends State<FlSwitch> with TickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final CurvedAnimation _thumbAnim;
  late final AnimationController _pressCtrl;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      value: widget.value ? 1.0 : 0.0,
      duration: const Duration(milliseconds: 280),
    );
    _thumbAnim = CurvedAnimation(
      parent: _ctrl,
      curve: Curves.easeOutBack,
      reverseCurve: Curves.easeOutBack.flipped,
    );
    _pressCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 140),
      reverseDuration: const Duration(milliseconds: 180),
    );
  }

  @override
  void didUpdateWidget(FlSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value && !_dragging) {
      if (widget.value) {
        _ctrl.forward();
      } else {
        _ctrl.reverse();
      }
    }
  }

  @override
  void dispose() {
    _thumbAnim.dispose();
    _ctrl.dispose();
    _pressCtrl.dispose();
    super.dispose();
  }

  void _commitValue(bool next) {
    if (widget.onChanged == null) return;
    if (next != widget.value) {
      HapticFeedback.selectionClick();
      widget.onChanged!(next);
    }
    if (next) {
      _ctrl.forward();
    } else {
      _ctrl.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = widget.onChanged != null;
    final offTrack = FlSurfaceLevel.inset.colorOf(scheme);
    const trackW = 54.0;
    const trackH = 31.0;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => _pressCtrl.forward() : null,
      onTapUp: enabled
          ? (_) {
              _pressCtrl.reverse();
              _commitValue(!widget.value);
            }
          : null,
      onTapCancel: enabled ? () => _pressCtrl.reverse() : null,
      onHorizontalDragStart: enabled
          ? (_) {
              _dragging = true;
              _pressCtrl.forward();
            }
          : null,
      onHorizontalDragUpdate: enabled
          ? (details) {
              final nextVal = ((details.localPosition.dx - 14.0) / (trackW - 28.0))
                  .clamp(0.0, 1.0);
              _ctrl.value = nextVal;
            }
          : null,
      onHorizontalDragEnd: enabled
          ? (details) {
              _dragging = false;
              _pressCtrl.reverse();
              final vx = details.velocity.pixelsPerSecond.dx;
              final bool target;
              if (vx > 80) {
                target = true;
              } else if (vx < -80) {
                target = false;
              } else {
                target = _ctrl.value >= 0.5;
              }
              _commitValue(target);
            }
          : null,
      onHorizontalDragCancel: enabled
          ? () {
              _dragging = false;
              _pressCtrl.reverse();
              if (widget.value) {
                _ctrl.forward();
              } else {
                _ctrl.reverse();
              }
            }
          : null,
      child: AnimatedBuilder(
        animation: Listenable.merge([_ctrl, _pressCtrl]),
        builder: (context, _) {
          final colorT = _ctrl.value.clamp(0.0, 1.0);
          final posT = _dragging ? colorT : _thumbAnim.value;
          final press = Curves.easeOutCubic.transform(_pressCtrl.value);
          final flightStretch = math.sin(math.pi * colorT) * 7.0;
          final thumbW = 25.0 + flightStretch + 6.0 * press;
          final thumbH = 25.0 + 2.0 * press;
          final maxTravel = trackW - thumbW - 6.0;
          final left = 3.0 + maxTravel * posT;
          final top = (trackH - thumbH) / 2;
          final trackColor = Color.lerp(offTrack, scheme.primary, colorT)!;
          final useGlass = press > 0.02 && LiquidGlassScope.of(context);

          final Widget thumbWidget = useGlass
              ? LiquidGlassPane(
                  style: LiquidGlassStyle.lens(scheme).scale(press),
                  borderRadius: FlCorner.full,
                  holdPadding: 14.0,
                  shadows: FlShadows.lens(context)
                      .map(
                        (s) => BoxShadow(
                          color: s.color.withValues(alpha: s.color.a * press),
                          offset: s.offset,
                          blurRadius: s.blurRadius,
                          spreadRadius: s.spreadRadius,
                        ),
                      )
                      .toList(),
                  interactiveGlow: false,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: Colors.white.withValues(alpha: (1.0 - press).clamp(0.0, 1.0)),
                      shape: FlShape.full,
                    ),
                  ),
                )
              : DecoratedBox(
                  decoration: ShapeDecoration(
                    color: Colors.white,
                    shape: FlShape.full,
                    shadows: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.18),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                );

          final Widget switchBody = SizedBox(
            width: trackW,
            height: trackH,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: trackColor,
                      shape: FlShape.full,
                    ),
                  ),
                ),
                Positioned(
                  left: left,
                  top: top,
                  width: thumbW,
                  height: thumbH,
                  child: thumbWidget,
                ),
              ],
            ),
          );

          return enabled ? switchBody : Opacity(opacity: 0.48, child: switchBody);
        },
      ),
    );
  }
}

/// FlClash-style transparent Floating Header backed by an 8-step eased edge-fade
/// gradient (`16dp` overhang below bar) so scrolling cards glide smoothly under it.
class FlFloatingHeader extends StatelessWidget {
  final String title;
  final Widget? leading;
  final List<Widget> actions;

  const FlFloatingHeader({
    super.key,
    required this.title,
    this.leading,
    this.actions = const [],
  });

  static const double barHeight = 60.0;
  static const double overhang = 28.0;

  static double topClearance(BuildContext context) =>
      MediaQuery.paddingOf(context).top + barHeight + 6.0;

  @override
  Widget build(BuildContext context) {
    final safeTop = MediaQuery.paddingOf(context).top;
    final pageBg = FlSurfaceLevel.page.colorOf(Theme.of(context).colorScheme);
    final totalFadeHeight = safeTop + barHeight + overhang;

    // Hold a crisp 0.96 mist backing across status bar + upper title centerline so
    // scrolling cards never clash with the bold header title, then ease smoothly out
    // over 8 Curves.easeInOut steps across the lower overhang (matching FlClash FloatingHeader).
    final solidFrac = totalFadeHeight > 0
        ? ((safeTop + barHeight * 0.56) / totalFadeHeight).clamp(0.0, 0.84)
        : 0.0;
    const steps = 8;
    final stops = <double>[
      if (solidFrac > 0.001) 0.0,
      for (int i = 0; i <= steps; i++) solidFrac + (1.0 - solidFrac) * (i / steps),
    ];
    final colors = <Color>[
      if (solidFrac > 0.001) pageBg.withValues(alpha: 0.96),
      for (int i = 0; i <= steps; i++)
        pageBg.withValues(
          alpha: (0.96 * (1.0 - Curves.easeInOut.transform(i / steps))).clamp(0.0, 1.0),
        ),
    ];

    return SizedBox(
      height: totalFadeHeight,
      width: double.infinity,
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: colors,
                    stops: stops,
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: safeTop,
            left: 16,
            right: 16,
            height: barHeight,
            child: Row(
              children: [
                if (leading != null) ...[
                  leading!,
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    switchInCurve: Curves.easeOut,
                    switchOutCurve: Curves.easeIn,
                    layoutBuilder: (currentChild, previousChildren) => Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        ...previousChildren,
                        if (currentChild != null) currentChild,
                      ],
                    ),
                    child: Text(
                      title,
                      key: ValueKey<String>(title),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FlText.pageTitle(context),
                    ),
                  ),
                ),
                if (actions.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (int i = 0; i < actions.length; i++) ...[
                        if (i > 0) const SizedBox(width: 8),
                        actions[i],
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
