import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/subscription_enforcement_signal.dart';
import '../models/subscription_status.dart';
import '../providers/auth_provider.dart';
import '../providers/main_navigation_provider.dart';
import '../providers/guided_tour_provider.dart';
import '../providers/secure_storage_service.dart';
import '../providers/studio_setup_progress_provider.dart';
import '../widgets/guided_tour_overlay.dart';
import '../widgets/guided_tour_target.dart';
import '../widgets/setup_progress_banner.dart';
import '../providers/subscription_enforcement_provider.dart';
import '../providers/subscription_status_provider.dart';
import 'members_page.dart';
import 'reservations_page.dart';
import 'payments_page.dart';
import 'attendance_page.dart';
import 'reports_page.dart';
import 'settings_page.dart';
import '../l10n/app_localizations.dart';
import '../widgets/subscription_settings_section.dart';
import '../models/studio_setup_progress.dart';
import '../theme/app_design_tokens.dart';

class MainPage extends ConsumerStatefulWidget {
  /// Route name used when MainPage is pushed (login, registration), so
  /// callers can pop back to the shell that hosts the guided tour without
  /// assuming it is the first route (EntryPage usually is).
  static const routeName = '/main';

  /// Route hosting the main shell: the named route when present, otherwise
  /// the first route (MainPage as `home`).
  static bool isHostRoute(Route<dynamic> route) =>
      route.settings.name == routeName || route.isFirst;

  const MainPage({super.key});

  @override
  ConsumerState<MainPage> createState() => _MainPageState();
}

class _MainPageState extends ConsumerState<MainPage>
    with WidgetsBindingObserver {
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Informational only: never gates access, failures are tolerated.
    // Cached for dispose(), where neither `ref` nor ancestor lookups are
    // allowed.
    _tour = ref.read(guidedTourControllerProvider.notifier);
    _continueAction = ref.read(setupContinueActionProvider.notifier);
    // Resume unfinished setup automatically once everything it depends on is
    // ready: verified ownership and loaded progress. Targets are mounted by
    // then (first frame of MainPage). Ownership may be confirmed after the
    // first frame when the profile refresh lands late.
    _autoStartSub = ref.listenManual<StudioSetupProgressState>(
      studioSetupProgressProvider,
      (_, _) => _maybeAutoStartTour(),
    );
    _ownerSub = ref.listenManual<bool>(
      authProvider.select((auth) => auth.isStudioOwner),
      (_, _) => _maybeAutoStartTour(),
    );
    // A transient failure at entry (timeout, 5xx, offline) must not hide the
    // banner for the whole session: retry on the next tab change. No polling.
    _tabSub = ref.listenManual<String?>(activeMainTabProvider, (_, _) {
      if (ref.read(studioSetupProgressProvider).status ==
          StudioSetupProgressStatus.unavailable) {
        ref.read(studioSetupProgressProvider.notifier).requestRefresh();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(studioSetupProgressProvider.notifier).fetch();
      // "Continue setup" starts the guided tour (first target: Settings).
      _continueAction.state = _startSetupTour;
      _maybeAutoStartTour();
    });
  }

  late final ProviderSubscription<StudioSetupProgressState> _autoStartSub;
  late final ProviderSubscription<bool> _ownerSub;
  late final ProviderSubscription<String?> _tabSub;
  bool _autoStartChecking = false;

  Future<void> _maybeAutoStartTour() async {
    if (_autoStartChecking || !mounted) return;
    final auth = ref.read(authProvider);
    final progressState = ref.read(studioSetupProgressProvider);
    final scope = guidedTourScopeOf(auth);
    // Cheap gates before touching storage. A non-owner result is not final:
    // ownership can still be confirmed by a late profile refresh.
    if (scope == null || !progressState.hasProgress || !auth.isStudioOwner) {
      return;
    }
    if (ref.read(guidedTourAutoStartedSessionProvider) ==
        auth.sessionGeneration) {
      return;
    }
    _autoStartChecking = true;
    try {
      final dismissed = await ref
          .read(secureStorageServiceProvider)
          .isGuidedTourDismissed(scope.studioId, scope.userId);
      if (!mounted) return;
      // Re-read: the session or progress may have changed while awaiting.
      final currentAuth = ref.read(authProvider);
      final currentProgress = ref.read(studioSetupProgressProvider);
      if (currentAuth.sessionGeneration != auth.sessionGeneration) return;
      final shouldStart = shouldAutoStartGuidedTour(
        auth: currentAuth,
        progress: currentProgress,
        tourActive: ref.read(guidedTourControllerProvider).isActive,
        autoStartedThisSession:
            ref.read(guidedTourAutoStartedSessionProvider) ==
            currentAuth.sessionGeneration,
        dismissed: dismissed,
      );
      // One evaluation per session: a skipped, completed, legacy or already
      // running tour is never re-checked until the next login/restart.
      ref.read(guidedTourAutoStartedSessionProvider.notifier).state =
          currentAuth.sessionGeneration;
      if (!shouldStart) return;
      _startSetupTour(
        currentProgress.progress!,
        currentProgress.progress!.nextMissingRequirement,
      );
    } finally {
      _autoStartChecking = false;
    }
  }

  late final GuidedTourController _tour;
  late final StateController<SetupContinueAction?> _continueAction;

  void _startSetupTour(StudioSetupProgress progress, String? next) {
    // Always resume from the first missing requirement of the current
    // server progress, regardless of what the caller suggests.
    _tour.startSetupTour(
      progress: progress,
      nextRequirement: progress.nextMissingRequirement ?? next,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autoStartSub.close();
    _ownerSub.close();
    _tabSub.close();
    // Providers must not be modified during dispose (may run mid-build);
    // defer the cleanup to the next microtask and guard against a container
    // that was torn down together with this page.
    final tour = _tour;
    final continueAction = _continueAction;
    final startAction = _startSetupTour;
    Future.microtask(() {
      if (continueAction.mounted &&
          identical(continueAction.state, startAction)) {
        continueAction.state = null;
      }
      if (tour.mounted) tour.stop();
    });
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Setup may have progressed elsewhere; one refresh on resume, no polling.
    if (state == AppLifecycleState.resumed) {
      ref.read(studioSetupProgressProvider.notifier).requestRefresh();
    }
  }

  /// "Continue setup": hand off to the registered guided-tour action when
  /// present; otherwise fall back to the Settings tab where setup records
  /// are created. Never opens the legacy wizard.
  void _continueSetup(
    StudioSetupProgress progress,
    String? nextRequirement,
    List<_NavItem> navItems,
  ) {
    final action = ref.read(setupContinueActionProvider);
    if (action != null) {
      action(progress, nextRequirement);
      return;
    }
    final settingsIndex = navItems.indexWhere(
      (item) => item.permissionKey == 'settings',
    );
    if (settingsIndex >= 0 && settingsIndex != _selectedIndex) {
      setState(() => _selectedIndex = settingsIndex);
    }
  }

  late String _role;
  late String _token;
  late List<int> _assignedSalonIds;

  List<_NavItem> _navItems(BuildContext context, List<String> permissions) {
    final loc = AppLocalizations.of(context);
    final items = <_NavItem>[
      _NavItem(
        loc?.translate('members') ?? 'Members',
        Icons.people,
        MembersPage(
          token: _token,
          role: _role,
          assignedSalonIds: _assignedSalonIds,
        ),
        permissionKey: 'members',
      ),
      _NavItem(
        // Compact bottom-nav label ('Rezervasyonlar' truncates on narrow widths); page title unaffected.
        'Rezervasyon',
        Icons.calendar_today,
        ReservationsPage(
          token: _token,
          role: _role,
          assignedSalonIds: _assignedSalonIds,
        ),
        permissionKey: 'reservations',
      ),
      _NavItem(
        loc?.translate('finance') ?? 'Finance',
        Icons.payment,
        PaymentsPage(
          token: _token,
          isAdmin: _role == 'admin',
          instructorSalonIds: _assignedSalonIds,
        ),
        permissionKey: 'payments',
      ),
      _NavItem(
        loc?.translate('attendance') ?? 'Attendance',
        Icons.check,
        AttendancePage(
          token: _token,
          isAdmin: _role == 'admin',
          instructorSalonIds: _assignedSalonIds,
        ),
        permissionKey: 'attendances',
      ),
      _NavItem(
        loc?.translate('reports') ?? 'Reports',
        Icons.bar_chart,
        const ReportsPage(),
        permissionKey: 'reports',
      ),
      _NavItem(
        loc?.translate('settings') ?? 'Settings',
        Icons.settings,
        const SettingsPage(),
        permissionKey: 'settings',
      ),
    ];
    if (_role == 'admin') return items;
    // For instructor, filter by permission keys
    print('[Nav] active permissions: $permissions');
    return items
        .where(
          (item) =>
              permissions.contains(item.permissionKey) ||
              item.permissionKey == 'settings',
        )
        .toList();
  }

  /// Publishes the visible tab so pages can defer work until shown. Deferred
  /// to post-frame because providers must not be written during build.
  void _publishActiveTab(String? key) {
    if (ref.read(activeMainTabProvider) == key) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ref.read(activeMainTabProvider) == key) return;
      ref.read(activeMainTabProvider.notifier).state = key;
    });
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authProvider);
    final enforcementState = ref.watch(subscriptionEnforcementProvider);
    _role = auth.role ?? '';
    _token = auth.token ?? '';
    _assignedSalonIds = auth.assignedSalonIds;
    final isAdmin = _role == 'admin';

    if (enforcementState.signal != null) {
      _publishActiveTab(null);
      return _SubscriptionRecoveryScaffold(
        isAdmin: isAdmin,
        isCheckUnavailable:
            enforcementState.signal!.kind ==
            SubscriptionEnforcementSignalKind.checkUnavailable,
      );
    }

    final keyboardVisible = MediaQuery.of(context).viewInsets.bottom > 0;
    final isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;
    final navItems = _navItems(context, auth.permissions);
    // Clamp selectedIndex
    if (navItems.length > 1 && _selectedIndex >= navItems.length) {
      _selectedIndex = 0;
    }

    // 0 nav items: show safe message
    if (navItems.isEmpty) {
      _publishActiveTab(null);
      return Scaffold(
        backgroundColor: AppDesignTokens.backgroundPrimary,
        body: Center(
          child: Text(
            'Bu kullanıcı için yetkili sayfa bulunamadı.',
            style: AppTypography.sectionTitle,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    void onContinue(StudioSetupProgress progress, String? next) =>
        _continueSetup(progress, next, navItems);

    // 1 nav item: show only that page, no BottomNavigationBar
    if (navItems.length == 1) {
      _publishActiveTab(navItems[0].permissionKey);
      return Stack(
        children: [
          Scaffold(
            backgroundColor: AppDesignTokens.backgroundPrimary,
            body: _SetupBannerHost(
              onContinue: onContinue,
              child: navItems[0].page,
            ),
          ),
          const GuidedTourOverlay(),
        ],
      );
    }

    // 2 or more nav items: normal behavior
    final selectedItem = navItems[_selectedIndex];
    _publishActiveTab(selectedItem.permissionKey);
    final hideBottomNavigation =
        isLandscape && selectedItem.permissionKey == 'reservations';
    return Stack(
      children: [
        Scaffold(
          backgroundColor: AppDesignTokens.backgroundPrimary,
          body: _SetupBannerHost(
            onContinue: onContinue,
            child: IndexedStack(
              index: _selectedIndex,
              children: navItems.map((item) => item.page).toList(),
            ),
          ),
          bottomNavigationBar: (hideBottomNavigation || keyboardVisible)
              ? null
              : BottomNavigationBar(
                  backgroundColor: AppDesignTokens.surface,
                  selectedItemColor: AppDesignTokens.selectedForeground,
                  unselectedItemColor: AppDesignTokens.textMuted,
                  type: BottomNavigationBarType.fixed,
                  selectedFontSize: 11,
                  unselectedFontSize: 10,
                  currentIndex: _selectedIndex,
                  onTap: (index) {
                    setState(() => _selectedIndex = index);
                    // Original tab behaviour first; the tour merely observes.
                    ref
                        .read(guidedTourControllerProvider.notifier)
                        .notifyTargetActivated(
                          GuidedTourTargets.tab(navItems[index].permissionKey),
                        );
                  },
                  items: navItems
                      .map(
                        (item) => BottomNavigationBarItem(
                          icon: GuidedTourTarget(
                            id: GuidedTourTargets.tab(item.permissionKey),
                            child: Icon(item.icon),
                          ),
                          label: item.label,
                        ),
                      )
                      .toList(),
                ),
        ),
        const GuidedTourOverlay(),
      ],
    );
  }
}

class _NavItem {
  final String label;
  final IconData icon;
  final Widget page;
  final String permissionKey;
  _NavItem(this.label, this.icon, this.page, {required this.permissionKey});
}

/// Lays out the shared setup banner directly above the active tab content.
///
/// The MainPage Scaffold has no AppBar, so its body starts under the system
/// status bar while MediaQuery still reports the top inset for the tab's own
/// AppBar to consume. With the banner visible that produced two defects: the
/// banner was drawn under the status bar and the tab AppBar padded for the
/// inset again, leaving a gap below the banner. Here the banner absorbs the
/// top inset exactly once (SafeArea) and the inset is removed from the tab
/// content's MediaQuery. When the banner is hidden nothing is removed, so the
/// tab is laid out exactly as before. The widget tree shape is constant in
/// both states so tab pages keep their state when the banner toggles.
class _SetupBannerHost extends ConsumerWidget {
  final SetupContinueAction onContinue;
  final Widget child;

  const _SetupBannerHost({required this.onContinue, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final visible = shouldShowSetupProgressBanner(
      ref.watch(authProvider),
      ref.watch(studioSetupProgressProvider),
    );
    return Column(
      children: [
        if (visible)
          SafeArea(
            bottom: false,
            child: SetupProgressBanner(onContinue: onContinue),
          )
        else
          const SizedBox.shrink(),
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: visible,
            child: child,
          ),
        ),
      ],
    );
  }
}

class _SubscriptionRecoveryScaffold extends ConsumerWidget {
  final bool isAdmin;
  final bool isCheckUnavailable;

  const _SubscriptionRecoveryScaffold({
    required this.isAdmin,
    required this.isCheckUnavailable,
  });

  bool _isClearlyEffectiveStatus(SubscriptionStatus status) {
    final normalized = status.rawStatus.trim().toLowerCase();
    if (normalized == 'active' ||
        normalized == 'trial' ||
        normalized == 'trialing' ||
        normalized == 'grace_period' ||
        normalized == 'graceperiod' ||
        normalized == 'billing_retry' ||
        normalized == 'billingretry') {
      return true;
    }

    if (normalized == 'cancelled' || normalized == 'canceled') {
      final periodEnd =
          status.currentPeriodEndsAt ?? status.expiresAt ?? status.renewalAt;
      if (periodEnd == null) {
        return false;
      }
      return periodEnd.isAfter(DateTime.now());
    }

    return false;
  }

  Future<void> _handleRetry(WidgetRef ref) async {
    await ref.read(subscriptionStatusProvider.notifier).refresh();
    final refreshed = ref.read(subscriptionStatusProvider);
    if (refreshed.fetchState == SubscriptionFetchState.loaded &&
        refreshed.subscription != null &&
        _isClearlyEffectiveStatus(refreshed.subscription!)) {
      clearSubscriptionEnforcementSignal(ref.read);
      return;
    }

    if (isCheckUnavailable &&
        refreshed.fetchState == SubscriptionFetchState.loaded) {
      clearSubscriptionEnforcementSignal(ref.read);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final loc = AppLocalizations.of(context);

    final title = isCheckUnavailable
        ? (loc?.translate('subscriptionCheckUnavailableTitle') ??
              'Subscription check temporarily unavailable')
        : (loc?.translate('subscriptionRequiredTitle') ??
              'Subscription required');

    final description = isCheckUnavailable
        ? (loc?.translate('subscriptionCheckUnavailableDescription') ??
              'We could not verify subscription access right now. Please retry.')
        : isAdmin
        ? (loc?.translate('subscriptionRequiredAdminDescription') ??
              'Your session is active, but operational access is unavailable until subscription access is restored. Use Subscription settings to recover access.')
        : (loc?.translate('subscriptionRequiredInstructorDescription') ??
              'Operational access is unavailable because your studio subscription requires administrator action.');

    return Scaffold(
      backgroundColor: AppDesignTokens.backgroundPrimary,
      appBar: AppBar(
        backgroundColor: AppDesignTokens.surface,
        foregroundColor: AppDesignTokens.textPrimary,
        elevation: 0,
        title: Text(loc?.translate('settings') ?? 'Settings'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: AppTypography.sectionTitle),
                      const SizedBox(height: 8),
                      Text(description, style: AppTypography.body),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            style: AppButtonStyles.secondary,
                            onPressed: () => _handleRetry(ref),
                            icon: const Icon(Icons.refresh),
                            label: Text(loc?.translate('retry') ?? 'Retry'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (isAdmin) ...[
                const SizedBox(height: 12),
                SizedBox(
                  height: MediaQuery.of(context).size.height * 0.7,
                  child: SubscriptionSettingsSection(),
                ),
              ] else ...[
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      loc?.translate(
                            'subscriptionAdministratorActionRequired',
                          ) ??
                          'Please contact your studio administrator to restore subscription access.',
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
