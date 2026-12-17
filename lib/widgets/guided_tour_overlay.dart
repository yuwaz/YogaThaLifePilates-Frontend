import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../providers/guided_tour_provider.dart';
import '../theme/app_design_tokens.dart';

/// Full-screen tour layer: dims everything except a cutout over the current
/// target, blocks interaction outside that cutout, and shows a localized
/// tooltip with a directional arrow and a "Skip setup" action.
///
/// Place it as the top layer of a Stack that covers the page (including the
/// bottom navigation). Renders nothing while inactive, suspended, or when
/// the target cannot be resolved — the app is never blocked by a tour that
/// has nothing to point at.
class GuidedTourOverlay extends ConsumerStatefulWidget {
  const GuidedTourOverlay({super.key});

  static const double cutoutPadding = 8;
  static const double maxMissingTargetFrames = 12;

  @override
  ConsumerState<GuidedTourOverlay> createState() => _GuidedTourOverlayState();
}

class _GuidedTourOverlayState extends ConsumerState<GuidedTourOverlay>
    with WidgetsBindingObserver {
  Rect? _targetRect;
  String? _measuredTargetId;
  int _missingFrames = 0;
  bool _measureScheduled = false;
  GuidedTourTargetRegistry? _registry;

  /// `mounted` stays true while the element is merely deactivated (shell
  /// being torn down mid-tour), yet ancestor lookups such as `ref.read` and
  /// `MediaQuery` are unsafe then; measurements must skip that window.
  bool _active = true;

  /// While a creation form suspends the tour, "Skip setup" stays reachable
  /// above the dialog via the root overlay (never touching the form).
  OverlayEntry? _floatingSkip;
  late final GuidedTourController _controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final registry = ref.read(guidedTourRegistryProvider);
    registry.addListener(_scheduleMeasure);
    _registry = registry;
    _controller = ref.read(guidedTourControllerProvider.notifier);
  }

  @override
  void deactivate() {
    _active = false;
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _active = true;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _registry?.removeListener(_scheduleMeasure);
    _removeFloatingSkip();
    super.dispose();
  }

  void _syncFloatingSkip(GuidedTourState tour) {
    final wanted = tour.isActive && tour.suspended;
    if (wanted && _floatingSkip == null) {
      final overlay = Overlay.maybeOf(context, rootOverlay: true);
      if (overlay == null) return;
      final loc = AppLocalizations.of(context);
      final entry = OverlayEntry(
        builder: (ctx) {
          final safe = MediaQuery.paddingOf(ctx);
          return Positioned(
            right: 16,
            bottom: safe.bottom + 16,
            child: Material(
              key: const ValueKey('guidedTourFloatingSkip'),
              color: AppDesignTokens.surface,
              elevation: 6,
              borderRadius: BorderRadius.circular(999),
              child: TextButton.icon(
                onPressed: _controller.skip,
                icon: const Icon(Icons.close, size: 16),
                label: Text(loc?.translate('tourSkipSetup') ?? 'Skip setup'),
              ),
            ),
          );
        },
      );
      _floatingSkip = entry;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(_floatingSkip, entry)) return;
        overlay.insert(entry);
      });
    } else if (!wanted) {
      _removeFloatingSkip();
    }
  }

  void _removeFloatingSkip() {
    final entry = _floatingSkip;
    _floatingSkip = null;
    if (entry == null) return;
    if (entry.mounted) entry.remove();
    WidgetsBinding.instance.addPostFrameCallback((_) => entry.dispose());
  }

  @override
  void didChangeMetrics() => _scheduleMeasure();

  void _scheduleMeasure() {
    if (_measureScheduled || !mounted) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      if (mounted && _active) _measure();
    });
  }

  Future<void> _measure() async {
    if (!_active) return;
    final tour = ref.read(guidedTourControllerProvider);
    final step = tour.currentStep;
    if (step == null || tour.suspended) {
      if (_targetRect != null) setState(() => _targetRect = null);
      _missingFrames = 0;
      return;
    }
    final registry = ref.read(guidedTourRegistryProvider);
    var rect = registry.boundsOf(step.targetId);
    if (rect != null && _measuredTargetId != step.targetId) {
      // First time we see this step: bring an off-screen target into view.
      final viewport = MediaQuery.sizeOf(context);
      if (!(Offset.zero & viewport).overlaps(rect)) {
        await registry.ensureVisible(step.targetId);
        if (!mounted || !_active) return;
        rect = registry.boundsOf(step.targetId);
      }
    }
    if (rect == null) {
      _missingFrames++;
      if (_missingFrames >= GuidedTourOverlay.maxMissingTargetFrames) {
        // Target never appeared (permission removed, widget gone): end the
        // tour rather than leaving a dangling step.
        _missingFrames = 0;
        ref.read(guidedTourControllerProvider.notifier).stop();
        return;
      }
      if (_targetRect != null) setState(() => _targetRect = null);
      _scheduleMeasure();
      return;
    }
    _missingFrames = 0;
    if (rect != _targetRect || _measuredTargetId != step.targetId) {
      setState(() {
        _targetRect = rect;
        _measuredTargetId = step.targetId;
      });
    }
    // Re-measure after the *next* frame, whatever causes it (layout change,
    // keyboard, rotation). Post-frame callbacks do not schedule frames, so
    // an idle screen costs nothing — this is not polling.
    _scheduleMeasure();
  }

  @override
  Widget build(BuildContext context) {
    final tour = ref.watch(guidedTourControllerProvider);
    // Any state change re-measures after this frame's layout.
    _scheduleMeasure();
    _syncFloatingSkip(tour);

    final step = tour.currentStep;
    final rect = _targetRect;
    if (step == null ||
        tour.suspended ||
        rect == null ||
        _measuredTargetId != step.targetId) {
      return const SizedBox.shrink();
    }

    final loc = AppLocalizations.of(context);
    final cutout = rect.inflate(GuidedTourOverlay.cutoutPadding);

    return LayoutBuilder(
      key: const ValueKey('guidedTourOverlay'),
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final safe = MediaQuery.paddingOf(context);
        final card = Material(
          key: const ValueKey('guidedTourTooltip'),
          color: AppDesignTokens.surface,
          elevation: 6,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(step.title(loc), style: AppTypography.cardTitle),
                const SizedBox(height: 6),
                Text(step.body(loc), style: AppTypography.body),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    key: const ValueKey('guidedTourSkip'),
                    onPressed: () =>
                        ref.read(guidedTourControllerProvider.notifier).skip(),
                    child: Text(
                      loc?.translate('tourSkipSetup') ?? 'Skip setup',
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            // Visual dim with the transparent cutout (never hit-tested).
            IgnorePointer(
              child: CustomPaint(
                painter: _CutoutPainter(cutout: cutout),
                key: const ValueKey('guidedTourDim'),
              ),
            ),
            // Four absorbing panels leave only the cutout interactive, so
            // the target keeps its original tap behaviour untouched.
            ..._blockers(size, cutout),
            // Card + arrow positioned from the card's *measured* size so the
            // tooltip never covers the target and stays within safe bounds.
            CustomMultiChildLayout(
              delegate: _TooltipLayoutDelegate(safe: safe, cutout: cutout),
              children: [
                LayoutId(id: _TooltipSlot.card, child: card),
                LayoutId(
                  id: _TooltipSlot.arrow,
                  child: IgnorePointer(
                    child: _TooltipArrow(cutout: cutout, safe: safe),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  List<Widget> _blockers(Size size, Rect cutout) {
    final c = Rect.fromLTRB(
      cutout.left.clamp(0.0, size.width),
      cutout.top.clamp(0.0, size.height),
      cutout.right.clamp(0.0, size.width),
      cutout.bottom.clamp(0.0, size.height),
    );
    Widget block(Rect r, String name) => Positioned.fromRect(
      rect: r,
      child: AbsorbPointer(
        key: ValueKey('guidedTourBlock-$name'),
        child: const SizedBox.expand(),
      ),
    );
    return [
      block(Rect.fromLTRB(0, 0, size.width, c.top), 'top'),
      block(Rect.fromLTRB(0, c.bottom, size.width, size.height), 'bottom'),
      block(Rect.fromLTRB(0, c.top, c.left, c.bottom), 'left'),
      block(Rect.fromLTRB(c.right, c.top, size.width, c.bottom), 'right'),
    ];
  }
}

enum _TooltipSlot { card, arrow }

/// Tooltip/arrow geometry kept within safe screen bounds, computed from the
/// card's measured size. Pure so it can be unit-tested.
class TooltipPlacement {
  static const double margin = 16;
  static const double arrowHeight = 10;
  static const double arrowHalfWidth = 10;
  static const double maxCardWidth = 340;

  final bool below;
  final Offset cardOffset;
  final Offset arrowOffset;

  const TooltipPlacement({
    required this.below,
    required this.cardOffset,
    required this.arrowOffset,
  });

  static double cardWidthFor(double screenWidth) =>
      math.min(maxCardWidth, screenWidth - margin * 2);

  /// Side with more room wins; shared by card and arrow so they agree.
  static bool placeBelow({
    required Size screen,
    required EdgeInsets safe,
    required Rect cutout,
  }) {
    final spaceBelow = screen.height - safe.bottom - cutout.bottom;
    final spaceAbove = cutout.top - safe.top;
    return spaceBelow >= spaceAbove;
  }

  static TooltipPlacement compute({
    required Size screen,
    required EdgeInsets safe,
    required Rect cutout,
    required Size cardSize,
  }) {
    final minLeft = margin;
    final maxLeft = math.max(minLeft, screen.width - margin - cardSize.width);
    final cardLeft = (cutout.center.dx - cardSize.width / 2).clamp(
      minLeft,
      maxLeft,
    );

    final below = placeBelow(screen: screen, safe: safe, cutout: cutout);

    final minTop = safe.top + margin;
    final maxTop = math.max(
      minTop,
      screen.height - safe.bottom - margin - cardSize.height,
    );
    final double cardTop;
    final double arrowTop;
    if (below) {
      cardTop = (cutout.bottom + arrowHeight).clamp(minTop, maxTop);
      arrowTop = cardTop - arrowHeight;
    } else {
      cardTop = (cutout.top - arrowHeight - cardSize.height).clamp(
        minTop,
        maxTop,
      );
      arrowTop = cardTop + cardSize.height;
    }
    final arrowCenterX = cutout.center.dx.clamp(
      cardLeft + arrowHalfWidth + 8,
      cardLeft + cardSize.width - arrowHalfWidth - 8,
    );
    return TooltipPlacement(
      below: below,
      cardOffset: Offset(cardLeft, cardTop),
      arrowOffset: Offset(arrowCenterX - arrowHalfWidth, arrowTop),
    );
  }
}

class _TooltipLayoutDelegate extends MultiChildLayoutDelegate {
  final EdgeInsets safe;
  final Rect cutout;
  _TooltipLayoutDelegate({required this.safe, required this.cutout});

  @override
  void performLayout(Size size) {
    final cardWidth = TooltipPlacement.cardWidthFor(size.width);
    final cardSize = layoutChild(
      _TooltipSlot.card,
      BoxConstraints(minWidth: cardWidth, maxWidth: cardWidth),
    );
    layoutChild(
      _TooltipSlot.arrow,
      BoxConstraints.tight(
        const Size(
          TooltipPlacement.arrowHalfWidth * 2,
          TooltipPlacement.arrowHeight,
        ),
      ),
    );
    final placement = TooltipPlacement.compute(
      screen: size,
      safe: safe,
      cutout: cutout,
      cardSize: cardSize,
    );
    positionChild(_TooltipSlot.card, placement.cardOffset);
    positionChild(_TooltipSlot.arrow, placement.arrowOffset);
  }

  @override
  bool shouldRelayout(covariant _TooltipLayoutDelegate old) =>
      old.cutout != cutout || old.safe != safe;
}

/// Arrow that points at the target; shares the card's placement rule.
class _TooltipArrow extends StatelessWidget {
  final Rect cutout;
  final EdgeInsets safe;
  const _TooltipArrow({required this.cutout, required this.safe});

  @override
  Widget build(BuildContext context) {
    final below = TooltipPlacement.placeBelow(
      screen: MediaQuery.sizeOf(context),
      safe: safe,
      cutout: cutout,
    );
    return CustomPaint(
      key: ValueKey('guidedTourArrow-${below ? 'up' : 'down'}'),
      painter: _ArrowPainter(pointsUp: below),
    );
  }
}

class _CutoutPainter extends CustomPainter {
  final Rect cutout;
  _CutoutPainter({required this.cutout});

  @override
  void paint(Canvas canvas, Size size) {
    final full = Path()..addRect(Offset.zero & size);
    final hole = Path()
      ..addRRect(RRect.fromRectAndRadius(cutout, const Radius.circular(10)));
    final dim = Path.combine(PathOperation.difference, full, hole);
    canvas.drawPath(dim, Paint()..color = const Color(0x99000000));
  }

  @override
  bool shouldRepaint(covariant _CutoutPainter old) => old.cutout != cutout;
}

class _ArrowPainter extends CustomPainter {
  final bool pointsUp;
  _ArrowPainter({required this.pointsUp});

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    if (pointsUp) {
      path
        ..moveTo(0, size.height)
        ..lineTo(size.width / 2, 0)
        ..lineTo(size.width, size.height);
    } else {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width / 2, size.height)
        ..lineTo(size.width, 0);
    }
    path.close();
    canvas.drawPath(path, Paint()..color = AppDesignTokens.surface);
  }

  @override
  bool shouldRepaint(covariant _ArrowPainter old) => old.pointsUp != pointsUp;
}
