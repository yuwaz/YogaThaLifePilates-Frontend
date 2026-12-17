import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/studio_setup_progress.dart';
import '../widgets/setup_progress_banner.dart' show setupRequirementLabel;
import '../models/subscription_purchase_scope.dart';
import 'auth_provider.dart';
import 'main_navigation_provider.dart';
import 'secure_storage_service.dart';
import 'studio_setup_progress_provider.dart';
import 'subscription_enforcement_provider.dart' show ProviderReader;

/// Stable identifiers for UI targets the guided tour may highlight.
class GuidedTourTargets {
  static const String settingsTab = 'tab.settings';
  static String tab(String permissionKey) => 'tab.$permissionKey';

  /// Settings TabBar tab for a setup requirement's section.
  static String settingsSection(String requirement) =>
      'settings.section.$requirement';

  /// Existing "add" FAB of a setup requirement's section.
  static String settingsAdd(String requirement) => 'settings.add.$requirement';
}

/// Registry of mounted tour targets by stable id. Targets register their
/// [GlobalKey] while mounted; bounds are resolved lazily from render objects
/// so layout changes are always reflected at measure time.
class GuidedTourTargetRegistry extends ChangeNotifier {
  final Map<String, GlobalKey> _keys = {};

  void register(String id, GlobalKey key) {
    if (identical(_keys[id], key)) return;
    _keys[id] = key;
    notifyListeners();
  }

  void unregister(String id, GlobalKey key) {
    if (identical(_keys[id], key)) {
      _keys.remove(id);
      notifyListeners();
    }
  }

  bool isRegistered(String id) => _keys.containsKey(id);

  BuildContext? contextOf(String id) => _keys[id]?.currentContext;

  /// Global bounds of a mounted target, or null when it is missing or not
  /// laid out (never throws).
  Rect? boundsOf(String id) {
    final context = contextOf(id);
    if (context == null || !context.mounted) return null;
    final render = context.findRenderObject();
    if (render is! RenderBox || !render.hasSize || !render.attached) {
      return null;
    }
    final origin = render.localToGlobal(Offset.zero);
    return origin & render.size;
  }

  /// Scrolls an off-screen target into view where an ancestor Scrollable
  /// exists; no-op otherwise.
  Future<void> ensureVisible(String id) async {
    final context = contextOf(id);
    if (context == null || !context.mounted) return;
    if (Scrollable.maybeOf(context) == null) return;
    await Scrollable.ensureVisible(
      context,
      alignment: 0.5,
      duration: const Duration(milliseconds: 200),
    );
  }
}

final guidedTourRegistryProvider = Provider<GuidedTourTargetRegistry>((ref) {
  final registry = GuidedTourTargetRegistry();
  ref.onDispose(registry.dispose);
  return registry;
});

typedef TourText = String Function(AppLocalizations? loc);

class GuidedTourStep {
  final String targetId;
  final TourText title;
  final TourText body;

  /// Whether tapping the target completes the step. False for "add" steps,
  /// which only complete once refreshed server progress confirms the record.
  final bool advanceOnActivate;

  /// Step is skipped when this is true (e.g. the section is already open).
  final bool Function()? skipWhen;

  const GuidedTourStep({
    required this.targetId,
    required this.title,
    required this.body,
    this.advanceOnActivate = true,
    this.skipWhen,
  });
}

class GuidedTourState {
  final List<GuidedTourStep> steps;
  final int index;

  /// True while a route (form dialog, sheet) is on top of the tour page.
  final bool suspended;

  /// Setup requirement being walked through (null for ad-hoc tours).
  final String? requirement;

  /// Contextual guidance for one missing prerequisite: ends as soon as that
  /// requirement is satisfied instead of continuing with the full setup.
  final bool contextual;

  const GuidedTourState({
    this.steps = const [],
    this.index = 0,
    this.suspended = false,
    this.requirement,
    this.contextual = false,
  });

  bool get isActive => steps.isNotEmpty && index < steps.length;
  GuidedTourStep? get currentStep => isActive ? steps[index] : null;
  bool get isSetupTour => isActive && requirement != null;

  GuidedTourState copyWith({
    List<GuidedTourStep>? steps,
    int? index,
    bool? suspended,
    String? requirement,
    bool? contextual,
  }) {
    return GuidedTourState(
      steps: steps ?? this.steps,
      index: index ?? this.index,
      suspended: suspended ?? this.suspended,
      requirement: requirement ?? this.requirement,
      contextual: contextual ?? this.contextual,
    );
  }
}

class GuidedTourController extends StateNotifier<GuidedTourState> {
  final ProviderReader? _read;
  final void Function()? _onSkipped;

  GuidedTourController({ProviderReader? read, void Function()? onSkipped})
    : _read = read,
      _onSkipped = onSkipped,
      super(const GuidedTourState());

  /// User-initiated "Skip setup": stops immediately (open forms and server
  /// progress are untouched) and records the dismissal so the tour is never
  /// auto-started again for this studio/user. Manual Continue still works.
  /// Dismissing contextual guidance is not a setup dismissal.
  void skip() {
    final wasContextual = state.contextual;
    stop();
    if (!wasContextual) _onSkipped?.call();
  }

  /// Guidance for a single missing prerequisite (e.g. "no salon yet" when
  /// booking). Starts directly at that requirement; see [syncWithProgress].
  void startContextualSetup(String requirement) {
    state = GuidedTourState(
      steps: buildRequirementSteps(requirement, read: _read),
      requirement: requirement,
      contextual: true,
    );
    _skipSatisfiedSteps();
  }

  void start(List<GuidedTourStep> steps) {
    if (steps.isEmpty) return;
    state = GuidedTourState(steps: steps);
    _skipSatisfiedSteps();
  }

  /// Starts the setup walkthrough at [nextRequirement] (or the progress'
  /// priority next); each requirement = Settings tab → section → add button.
  void startSetupTour({
    required StudioSetupProgress progress,
    String? nextRequirement,
  }) {
    if (progress.setupCompleted) return;
    final requirement = nextRequirement ?? progress.nextMissingRequirement;
    if (requirement == null) return;
    _enterRequirement(requirement);
  }

  /// Called whenever refreshed server progress arrives. Advances only when
  /// the current requirement is confirmed satisfied; stops when complete.
  void syncWithProgress(StudioSetupProgress progress) {
    if (!state.isSetupTour) return;
    if (progress.setupCompleted) {
      stop();
      return;
    }
    if (!progress.isSatisfied(state.requirement!)) return;
    if (state.contextual) {
      // The prerequisite the user needed now exists; do not force the rest.
      stop();
      return;
    }
    final nextRequirement = progress.nextMissingRequirement;
    if (nextRequirement == null) {
      stop();
      return;
    }
    _enterRequirement(nextRequirement);
  }

  void _enterRequirement(String requirement) {
    state = GuidedTourState(
      steps: buildRequirementSteps(requirement, read: _read),
      requirement: requirement,
    );
    _skipSatisfiedSteps();
  }

  /// Re-checks `skipWhen` for the current step (e.g. the user navigated to
  /// Settings or the right section on their own).
  void reevaluateSkips() => _skipSatisfiedSteps();

  void _skipSatisfiedSteps() {
    var current = state;
    while (current.isActive &&
        (current.currentStep!.skipWhen?.call() ?? false)) {
      final nextIndex = current.index + 1;
      current = nextIndex >= current.steps.length
          ? const GuidedTourState()
          : current.copyWith(index: nextIndex, suspended: false);
    }
    if (!identical(current, state)) state = current;
  }

  void next() {
    if (!state.isActive) return;
    final nextIndex = state.index + 1;
    state = nextIndex >= state.steps.length
        ? const GuidedTourState()
        : state.copyWith(index: nextIndex, suspended: false);
    _skipSatisfiedSteps();
  }

  /// "Skip setup" and every cleanup path (logout, session change, page
  /// navigation, missing target) end the tour.
  void stop() {
    if (state.steps.isEmpty && !state.suspended) return;
    state = const GuidedTourState();
  }

  void suspend() {
    if (state.isActive && !state.suspended) {
      state = state.copyWith(suspended: true);
    }
  }

  void resume() {
    if (state.isActive && state.suspended) {
      state = state.copyWith(suspended: false);
    }
  }

  /// Called by the target's own tap handler (original behaviour preserved);
  /// advances only when the activated target is the current step and the
  /// step completes on activation.
  void notifyTargetActivated(String targetId) {
    final step = state.currentStep;
    if (step != null && step.targetId == targetId && step.advanceOnActivate) {
      next();
    }
  }
}

/// Session generation for which MainPage already evaluated/started the
/// automatic tour. Unfinished setup resumes on every login or app restart
/// until the owner explicitly skips it, but never twice within one session
/// (navigation, resume or progress refreshes must not restart it).
final guidedTourAutoStartedSessionProvider = StateProvider<int?>((ref) => null);

/// Studio/user identity of the current session (from the JWT), used to
/// scope persisted tour flags. Null when there is no valid staff session.
SubscriptionPurchaseScopeIdentity? guidedTourScopeOf(AuthState auth) {
  final token = auth.token;
  if (token == null || token.isEmpty) return null;
  return parseSubscriptionPurchaseScopeIdentityFromAuthToken(token);
}

/// Pure auto-start decision: verified owner, loaded progress that is
/// incomplete and not a legacy-wizard studio, no tour running, not yet
/// auto-started in this session and never explicitly skipped for this
/// studio/user. Unavailable progress simply yields false.
bool shouldAutoStartGuidedTour({
  required AuthState auth,
  required StudioSetupProgressState progress,
  required bool tourActive,
  required bool autoStartedThisSession,
  required bool dismissed,
}) {
  if (tourActive || autoStartedThisSession || dismissed) return false;
  if (!auth.isStudioOwner) return false;
  final data = progress.progress;
  if (!progress.hasProgress || data == null) return false;
  if (data.setupCompleted || data.legacyOnboardingCompleted) return false;
  final scope = guidedTourScopeOf(auth);
  return scope != null && scope.studioId == data.studioId;
}

final guidedTourControllerProvider =
    StateNotifierProvider<GuidedTourController, GuidedTourState>((ref) {
      final controller = GuidedTourController(
        read: ref.read,
        onSkipped: () {
          final scope = guidedTourScopeOf(ref.read(authProvider));
          if (scope == null) return;
          ref
              .read(secureStorageServiceProvider)
              .markGuidedTourDismissed(scope.studioId, scope.userId);
        },
      );
      // Logout / re-login / studio switch: tear the tour down.
      ref.listen<AuthState>(authProvider, (previous, next) {
        if (previous?.sessionGeneration != next.sessionGeneration ||
            previous?.token != next.token) {
          controller.stop();
        }
      });
      // Server progress is the only thing that completes an "add" step.
      ref.listen<StudioSetupProgressState>(studioSetupProgressProvider, (
        _,
        next,
      ) {
        final progress = next.progress;
        if (next.hasProgress && progress != null) {
          controller.syncWithProgress(progress);
        }
      });
      // Navigating to Settings / the right section by hand skips those steps.
      ref.listen<String?>(activeMainTabProvider, (_, _) {
        controller.reevaluateSkips();
      });
      ref.listen<String?>(settingsActiveSectionProvider, (_, _) {
        controller.reevaluateSkips();
      });
      return controller;
    });

/// Suspends the tour while popup routes (dialogs, sheets, menus) are open
/// and stops it when a full page is pushed over the tour's page.
class GuidedTourNavigatorObserver extends NavigatorObserver {
  final GuidedTourController Function() _controller;
  int _popupDepth = 0;

  GuidedTourNavigatorObserver(this._controller);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute == null) return; // first route of the app
    if (route is PopupRoute) {
      _popupDepth++;
      _controller().suspend();
    } else {
      _popupDepth = 0;
      _controller().stop();
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute) {
      _popupDepth = (_popupDepth - 1).clamp(0, 1 << 20);
      if (_popupDepth == 0) _controller().resume();
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    didPop(route, previousRoute);
  }
}

final guidedTourNavigatorObserverProvider =
    Provider<GuidedTourNavigatorObserver>((ref) {
      return GuidedTourNavigatorObserver(
        () => ref.read(guidedTourControllerProvider.notifier),
      );
    });

/// Whether the signed-in user may create setup records (backend:
/// `authorizePagePermission('settings')`). Others get an explanation only.
bool canManageSetupResources(AuthState auth) =>
    (auth.role ?? '').trim() == 'admin' ||
    auth.permissions.contains('settings');

/// Localized Settings section names per requirement (existing keys).
String setupSectionLabel(AppLocalizations? loc, String requirement) {
  const keys = {
    'salons': ('salon', 'Salons'),
    'equipment': ('equipment', 'Equipment'),
    'memberTypes': ('memberType', 'Member Types'),
    'paymentMethods': ('paymentMethods', 'Payment Methods'),
    'lessonPackages': ('lessonPackages', 'Lesson Packages'),
    'teachingUsers': ('instructors', 'Instructors'),
  };
  final entry = keys[requirement];
  if (entry == null) return requirement;
  return loc?.translate(entry.$1) ?? entry.$2;
}

/// Walkthrough for one setup requirement, reusing the real Settings UI:
/// 1) Settings tab (skipped when already selected), 2) the section tab
/// (skipped when already open), 3) the section's existing add button, which
/// completes only when refreshed server progress confirms the record.
List<GuidedTourStep> buildRequirementSteps(
  String requirement, {
  ProviderReader? read,
}) {
  bool settingsSelected() =>
      read != null && read(activeMainTabProvider) == 'settings';
  bool sectionOpen() =>
      read != null && read(settingsActiveSectionProvider) == requirement;

  String requirementLabel(AppLocalizations? loc) =>
      setupRequirementLabel(loc, requirement);

  return [
    GuidedTourStep(
      targetId: GuidedTourTargets.settingsTab,
      title: (loc) => loc?.translate('tourSettingsTabTitle') ?? 'Open Settings',
      body: (loc) =>
          (loc?.translate('tourSettingsTabBody') ??
                  'Your setup records live in Settings. Tap it to continue: %step.')
              .replaceAll('%step', requirementLabel(loc)),
      skipWhen: settingsSelected,
    ),
    GuidedTourStep(
      targetId: GuidedTourTargets.settingsSection(requirement),
      title: (loc) => (loc?.translate('tourSectionTitle') ?? 'Open %section')
          .replaceAll('%section', setupSectionLabel(loc, requirement)),
      body: (loc) =>
          (loc?.translate('tourSectionBody') ??
                  'Tap the %section tab to manage these records.')
              .replaceAll('%section', setupSectionLabel(loc, requirement)),
      skipWhen: sectionOpen,
    ),
    GuidedTourStep(
      targetId: GuidedTourTargets.settingsAdd(requirement),
      title: requirementLabel,
      body: (loc) =>
          loc?.translate('tourAddBody') ??
          'Tap + to open the form. The tour continues once the record is saved.',
      advanceOnActivate: false,
    ),
  ];
}
