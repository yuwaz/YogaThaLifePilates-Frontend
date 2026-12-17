import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/guided_tour_provider.dart';

/// Marks an existing widget as a guided-tour target under a stable [id].
/// Purely structural: it never changes layout or tap behaviour of [child].
class GuidedTourTarget extends ConsumerStatefulWidget {
  final String id;
  final Widget child;

  const GuidedTourTarget({super.key, required this.id, required this.child});

  @override
  ConsumerState<GuidedTourTarget> createState() => _GuidedTourTargetState();
}

class _GuidedTourTargetState extends ConsumerState<GuidedTourTarget> {
  final GlobalKey _key = GlobalKey();
  // Cached: `ref` must not be used from dispose().
  late final GuidedTourTargetRegistry _registry;

  @override
  void initState() {
    super.initState();
    _registry = ref.read(guidedTourRegistryProvider);
    _registry.register(widget.id, _key);
  }

  @override
  void didUpdateWidget(covariant GuidedTourTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      _registry.unregister(oldWidget.id, _key);
      _registry.register(widget.id, _key);
    }
  }

  @override
  void dispose() {
    _registry.unregister(widget.id, _key);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(key: _key, child: widget.child);
  }
}
