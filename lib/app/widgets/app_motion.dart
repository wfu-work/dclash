import 'package:flutter/material.dart';

/// User-selectable motion policy persisted in Settings -> Appearance.
enum AppMotionMode {
  /// Follow the OS Reduce Motion accessibility setting.
  system('system'),

  /// Always play full animations regardless of OS setting.
  full('full'),

  /// Minimize/disable animations across custom primitives and Flutter widgets.
  reduced('reduced');

  const AppMotionMode(this.value);
  final String value;

  static AppMotionMode fromValue(Object? raw) => switch (raw) {
    'full' => AppMotionMode.full,
    'reduced' => AppMotionMode.reduced,
    _ => AppMotionMode.system,
  };
}

/// Resolves whether animations should be reduced given user preference and OS setting.
bool resolveReducedMotion({
  required AppMotionMode mode,
  required bool platformDisableAnimations,
}) => switch (mode) {
  AppMotionMode.system => platformDisableAnimations,
  AppMotionMode.full => false,
  AppMotionMode.reduced => true,
};

/// Centralized motion tokens aligned with Codey's tactile desktop motion system:
/// crisp decelerating entrances, snappy exits, and finite zero-idle-CPU curves.
abstract final class AppMotionTokens {
  static const tactile = Duration(milliseconds: 140);
  static const row = Duration(milliseconds: 145);
  static const popupEnter = Duration(milliseconds: 160);
  static const popupExit = Duration(milliseconds: 110);
  static const enterContent = Duration(milliseconds: 180);
  static const expandEnter = Duration(milliseconds: 200);
  static const expandExit = Duration(milliseconds: 140);
  static const layout = Duration(milliseconds: 220);
  static const progress = Duration(milliseconds: 260);
  static const spinOnce = Duration(milliseconds: 520);

  static const slideContentY = 6.0;
  static const slidePopupY = -5.0;

  /// Crisp decelerating entrance curve (mirrors cubic-bezier(0.16, 1.0, 0.3, 1.0)).
  static const Curve enterCurve = Cubic(0.16, 1.0, 0.3, 1.0);

  /// Fast-accelerating exit curve (mirrors cubic-bezier(0.4, 0.0, 1.0, 1.0)).
  static const Curve exitCurve = Cubic(0.4, 0.0, 1.0, 1.0);

  /// Snappy tactile glide curve for sliding indicators and pills.
  static const Curve springCurve = Cubic(0.22, 1.0, 0.36, 1.0);
}

@immutable
class AppMotionData {
  const AppMotionData({required this.mode, required this.reduced});

  factory AppMotionData.fromPlatform(BuildContext context) => AppMotionData(
    mode: AppMotionMode.system,
    reduced: MediaQuery.disableAnimationsOf(context),
  );

  final AppMotionMode mode;
  final bool reduced;

  bool get enabled => !reduced;

  Duration duration(Duration normal) => reduced ? Duration.zero : normal;

  @override
  bool operator ==(Object other) =>
      other is AppMotionData && other.mode == mode && other.reduced == reduced;

  @override
  int get hashCode => Object.hash(mode, reduced);
}

class AppMotion extends InheritedWidget {
  const AppMotion({super.key, required this.data, required super.child});

  final AppMotionData data;

  static AppMotionData of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppMotion>()?.data ??
      AppMotionData.fromPlatform(context);

  @override
  bool updateShouldNotify(AppMotion oldWidget) => oldWidget.data != data;
}

/// Plays a finite subtle fade + vertical slide whenever [transitionKey] changes.
///
/// Initial mount renders statically at rest; reduced motion swaps immediately.
class AppContentTransition extends StatefulWidget {
  const AppContentTransition({
    super.key,
    required this.transitionKey,
    required this.child,
    this.slideOffset = AppMotionTokens.slideContentY,
  });

  final Object transitionKey;
  final Widget child;
  final double slideOffset;

  @override
  State<AppContentTransition> createState() => _AppContentTransitionState();
}

class _AppContentTransitionState extends State<AppContentTransition>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: AppMotionTokens.enterContent,
      value: 1,
    );
  }

  @override
  void didUpdateWidget(covariant AppContentTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transitionKey == widget.transitionKey) return;
    final motion = AppMotion.of(context);
    if (motion.reduced) {
      _controller.value = 1;
    } else {
      _controller
        ..duration = AppMotionTokens.enterContent
        ..forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final motion = AppMotion.of(context);
    if (motion.reduced) return widget.child;
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final t = AppMotionTokens.enterCurve.transform(_controller.value);
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, widget.slideOffset * (1 - t)),
            child: child,
          ),
        );
      },
    );
  }
}

/// Smoothly expands/collapses an inline detail panel with opacity and height
/// animation, collapsing to zero height when [visible] is false.
class AppAnimatedReveal extends StatelessWidget {
  const AppAnimatedReveal({
    super.key,
    required this.visible,
    required this.child,
  });

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final motion = AppMotion.of(context);
    if (motion.reduced) {
      return visible ? child : const SizedBox.shrink();
    }
    return ClipRect(
      child: AnimatedSize(
        duration: visible
            ? AppMotionTokens.expandEnter
            : AppMotionTokens.expandExit,
        curve: visible ? AppMotionTokens.enterCurve : AppMotionTokens.exitCurve,
        alignment: Alignment.topCenter,
        child: AnimatedOpacity(
          duration: visible
              ? AppMotionTokens.expandEnter
              : AppMotionTokens.expandExit,
          curve: visible
              ? AppMotionTokens.enterCurve
              : AppMotionTokens.exitCurve,
          opacity: visible ? 1 : 0,
          child: visible ? child : const SizedBox.shrink(),
        ),
      ),
    );
  }
}

/// Rotates a downward chevron 0° ↔ 180° when an expandable section toggles.
class AppRotatingChevron extends StatelessWidget {
  const AppRotatingChevron({
    super.key,
    required this.expanded,
    required this.child,
  });

  final bool expanded;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final motion = AppMotion.of(context);
    return AnimatedRotation(
      turns: expanded ? 0.5 : 0.0,
      duration: motion.duration(AppMotionTokens.tactile),
      curve: AppMotionTokens.enterCurve,
      child: child,
    );
  }
}

/// Subtle tactile scale-down feedback while pressed (zero frames when idle).
class AppPressScale extends StatefulWidget {
  const AppPressScale({
    super.key,
    required this.child,
    this.enabled = true,
    this.pressedScale = 0.95,
  });

  final Widget child;
  final bool enabled;
  final double pressedScale;

  @override
  State<AppPressScale> createState() => _AppPressScaleState();
}

class _AppPressScaleState extends State<AppPressScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final motion = AppMotion.of(context);
    final active = widget.enabled && motion.enabled && _pressed;
    return Listener(
      onPointerDown: widget.enabled ? (_) => _setPressed(true) : null,
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: active ? widget.pressedScale : 1.0,
        duration: motion.duration(AppMotionTokens.tactile),
        curve: AppMotionTokens.enterCurve,
        child: widget.child,
      ),
    );
  }
}

class AppSegmentOption<T> {
  const AppSegmentOption({required this.value, required this.label, this.key});

  final T value;
  final String label;
  final Key? key;
}

/// Compact desktop segmented control with a gliding Magic Move active pill.
class AppSlidingSegmentedControl<T> extends StatelessWidget {
  const AppSlidingSegmentedControl({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final List<AppSegmentOption<T>> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final motion = AppMotion.of(context);
    final selectedIndex = options
        .indexWhere((option) => option.value == value)
        .clamp(0, options.length - 1);
    final alignX = options.length <= 1
        ? 0.0
        : -1.0 + (2.0 * selectedIndex / (options.length - 1));

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: colors.outlineVariant.withValues(alpha: 0.7),
          width: 0.5,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(2.5),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final hasBoundedWidth = constraints.hasBoundedWidth;
            final segmentWidth = hasBoundedWidth
                ? constraints.maxWidth / options.length
                : null;
            return Stack(
              children: [
                if (segmentWidth != null)
                  Positioned.fill(
                    child: AnimatedAlign(
                      alignment: Alignment(alignX, 0),
                      duration: motion.duration(AppMotionTokens.layout),
                      curve: AppMotionTokens.springCurve,
                      child: SizedBox(
                        width: segmentWidth,
                        height: double.infinity,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(
                              color: colors.outlineVariant.withValues(
                                alpha: 0.65,
                              ),
                              width: 0.5,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: theme.brightness == Brightness.dark
                                      ? 0.24
                                      : 0.06,
                                ),
                                blurRadius: 4,
                                offset: const Offset(0, 1),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                Row(
                  mainAxisSize: hasBoundedWidth
                      ? MainAxisSize.max
                      : MainAxisSize.min,
                  children: [
                    for (final option in options)
                      Expanded(
                        flex: hasBoundedWidth ? 1 : 0,
                        child: Semantics(
                          button: true,
                          selected: option.value == value,
                          label: option.label,
                          child: InkWell(
                            key: option.key,
                            borderRadius: BorderRadius.circular(7),
                            onTap: option.value == value
                                ? null
                                : () => onChanged(option.value),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              child: Center(
                                child: AnimatedDefaultTextStyle(
                                  duration: motion.duration(
                                    AppMotionTokens.tactile,
                                  ),
                                  curve: AppMotionTokens.enterCurve,
                                  style:
                                      (theme.textTheme.labelMedium ??
                                              const TextStyle(fontSize: 12))
                                          .copyWith(
                                            fontSize: 12,
                                            height: 1.25,
                                            color: option.value == value
                                                ? colors.onSurface
                                                : colors.onSurfaceVariant,
                                            fontWeight: option.value == value
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                          ),
                                  child: Text(
                                    option.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Vertical Magic Move sliding highlight track for equal-height sidebar items.
class AppSlidingNavTrack extends StatelessWidget {
  const AppSlidingNavTrack({
    super.key,
    required this.selectedIndex,
    required this.itemCount,
    required this.child,
    this.itemSpacing = 4,
    this.borderRadius = 10,
  });

  final int selectedIndex;
  final int itemCount;
  final Widget child;
  final double itemSpacing;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final motion = AppMotion.of(context);
    final clamped = selectedIndex.clamp(0, itemCount - 1);
    final alignY = itemCount <= 1
        ? 0.0
        : -1.0 + (2.0 * clamped / (itemCount - 1));
    return Stack(
      children: [
        Positioned.fill(
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (!constraints.hasBoundedHeight || itemCount <= 0) {
                return const SizedBox.shrink();
              }
              final totalGaps = itemSpacing * (itemCount - 1);
              final itemHeight =
                  (constraints.maxHeight - totalGaps).clamp(
                    0.0,
                    double.infinity,
                  ) /
                  itemCount;
              return AnimatedAlign(
                alignment: Alignment(0, alignY),
                duration: motion.duration(AppMotionTokens.layout),
                curve: AppMotionTokens.springCurve,
                child: SizedBox(
                  width: double.infinity,
                  height: itemHeight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(borderRadius),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        child,
      ],
    );
  }
}
