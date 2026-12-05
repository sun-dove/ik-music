import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';

import '../../l10n/ik_player_alignment_strings.dart';

/// 自动跟随保留上一段速度，拖动、滚轮和立即定位仍使用原生滚动行为。
class IkLyricScrollController extends ScrollController {
  void followLine(
    BuildContext line, {
    required double alignment,
    required bool immediately,
  }) {
    if (!hasClients) return;
    final row = line.findRenderObject();
    if (row == null) return;
    final viewport = RenderAbstractViewport.of(row);
    final target = viewport
        .getOffsetToReveal(row, alignment)
        .offset
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (immediately) {
      jumpTo(target);
    } else {
      (position as _IkLyricScrollPosition).follow(target);
    }
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _IkLyricScrollPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
  );
}

class _IkLyricScrollPosition extends ScrollPositionWithSingleContext {
  _IkLyricScrollPosition({
    required super.physics,
    required super.context,
    required super.initialPixels,
    required super.keepScrollOffset,
    super.oldPosition,
  });

  void follow(double target) {
    final previous = activity;
    if (previous is _IkLyricScrollActivity &&
        (previous.target - target).abs() < .01) {
      return;
    }
    final distance = target - pixels;
    if (distance.abs() < .01) return;
    final velocity = previous is _IkLyricScrollActivity
        ? previous.velocity
        : 0.0;
    final continuedVelocity = velocity.sign == distance.sign
        ? velocity.clamp(-distance.abs() * 15, distance.abs() * 15)
        : 0.0;
    beginActivity(
      _IkLyricScrollActivity(
        this,
        target: target,
        simulation: SpringSimulation(
          const SpringDescription(mass: 1, stiffness: 225, damping: 30),
          pixels,
          target,
          continuedVelocity,
          snapToEnd: true,
          tolerance: const Tolerance(distance: .05, velocity: .3),
        ),
        vsync: context.vsync,
      ),
    );
  }
}

class _IkLyricScrollActivity extends DrivenScrollActivity {
  _IkLyricScrollActivity(
    ScrollActivityDelegate delegate, {
    required this.target,
    required Simulation simulation,
    required TickerProvider vsync,
  }) : super.simulation(delegate, simulation, vsync: vsync);

  final double target;

  @override
  bool get shouldIgnorePointer => false;
}

class IkLyricBrowseScope extends InheritedWidget {
  const IkLyricBrowseScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<IkLyricBrowseScope>() != null;

  @override
  bool updateShouldNotify(IkLyricBrowseScope oldWidget) => false;
}

/// 两端沿用各自的歌词行、手势与跟随计时，只共享视口选行和行内跳转。
class IkLyricBrowseList extends StatefulWidget {
  const IkLyricBrowseList({
    super.key,
    required this.scrollKey,
    required this.controller,
    required this.padding,
    required this.enabled,
    required this.browsing,
    required this.lineKeys,
    required this.children,
    required this.targetFor,
    required this.onJump,
    required this.color,
    this.onLineMetricsChanged,
  });

  final Key scrollKey;
  final ScrollController controller;
  final EdgeInsets padding;
  final bool enabled, browsing;
  final List<GlobalKey> lineKeys;
  final List<Widget> children;
  final Duration Function(int) targetFor;
  final ValueChanged<int> onJump;
  final Color color;
  final VoidCallback? onLineMetricsChanged;

  @override
  State<IkLyricBrowseList> createState() => _IkLyricBrowseListState();
}

class _IkLyricBrowseListState extends State<IkLyricBrowseList> {
  int? _selected;
  double _firstHeight = 48, _lastHeight = 48;
  bool _pending = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(IkLyricBrowseList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onScroll);
      widget.controller.addListener(_onScroll);
    }
    if (oldWidget.lineKeys != widget.lineKeys || !widget.browsing) {
      _selected = null;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll() {
    if (widget.enabled && widget.browsing) _scheduleMeasure();
  }

  void _scheduleMeasure() {
    if (_pending) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (!mounted || !widget.enabled || widget.lineKeys.isEmpty) return;
      final viewport = context.findRenderObject()! as RenderBox;
      RenderBox row(int index) =>
          widget.lineKeys[index].currentContext!.findRenderObject()!
              as RenderBox;
      final last = widget.lineKeys.length - 1;
      final firstHeight = row(0).size.height;
      final lastHeight = row(last).size.height;
      int? selected;
      if (widget.browsing) {
        final center = viewport.size.height / 2;
        double middle(int i) {
          final box = row(i);
          return box
              .localToGlobal(box.size.center(Offset.zero), ancestor: viewport)
              .dy;
        }

        var low = 0, high = last;
        while (low < high) {
          final mid = (low + high) ~/ 2;
          if (middle(mid) < center) {
            low = mid + 1;
          } else {
            high = mid;
          }
        }
        selected =
            low > 0 && center - middle(low - 1) <= (middle(low) - center).abs()
            ? low - 1
            : low;
      }
      final metricsChanged =
          _firstHeight != firstHeight || _lastHeight != lastHeight;
      if (_selected != selected || metricsChanged) {
        setState(() {
          _selected = selected;
          _firstHeight = firstHeight;
          _lastHeight = lastHeight;
        });
        if (metricsChanged) widget.onLineMetricsChanged?.call();
      }
    });
  }

  Widget _list(EdgeInsets padding, List<Widget> rows) => SingleChildScrollView(
    key: widget.scrollKey,
    controller: widget.controller,
    padding: padding,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return _list(widget.padding, widget.children);
    _scheduleMeasure();
    return LayoutBuilder(
      builder: (context, constraints) {
        final inset = widget.padding.copyWith(
          top: math.max(0, (constraints.maxHeight - _firstHeight) / 2),
          bottom: math.max(0, (constraints.maxHeight - _lastHeight) / 2),
        );
        if (!widget.browsing) return _list(inset, widget.children);
        final gutter = math.min(
          constraints.maxWidth * .24,
          math.max(48.0, MediaQuery.textScalerOf(context).scale(12) * 3.8 + 8),
        );
        return _list(inset, [
          for (final (i, child) in widget.children.indexed)
            DecoratedBox(
              decoration: BoxDecoration(
                color: i == _selected
                    ? widget.color.withValues(alpha: .10)
                    : null,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: child,
                  ),
                  if (i == _selected) ...[
                    Positioned(
                      left: 3,
                      width: gutter - 5,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          _time(widget.targetFor(i)),
                          key: const ValueKey('ik-lyric-browse-time'),
                          style: TextStyle(
                            fontSize: 12,
                            color: widget.color,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 0,
                      child: IconButton(
                        key: const ValueKey('ik-lyric-browse-jump'),
                        tooltip: IkPlayerAlignmentStrings.playFromLine,
                        onPressed: () => widget.onJump(i),
                        color: widget.color,
                        icon: const Icon(Icons.play_arrow_rounded),
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ]);
      },
    );
  }

  String _time(Duration time) =>
      '${time.inMinutes.toString().padLeft(2, '0')}:'
      '${(time.inSeconds % 60).toString().padLeft(2, '0')}';
}
