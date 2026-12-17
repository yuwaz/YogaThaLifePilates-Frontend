import 'dart:convert';

import '../l10n/app_localizations.dart';
import '../models/lesson_package.dart' as model_lesson;
import '../providers/lesson_packages_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import '../api_config.dart';
import '../providers/auth_provider.dart';
import '../providers/session_lifecycle_provider.dart';
import '../providers/payment_methods_provider.dart' as payment_methods;
import '../providers/member_types_provider.dart' as member_types;
import '../models/salon.dart';
import '../models/equipment.dart';
import '../models/instructor.dart' as model;
import '../providers/salons_provider.dart';
import '../providers/equipment_provider.dart';
import '../providers/instructors_provider.dart' show instructorsProvider;
import '../providers/locale_provider.dart';
import '../providers/guided_tour_provider.dart';
import '../providers/main_navigation_provider.dart';
import '../widgets/dismiss_keyboard.dart';
import '../widgets/guided_tour_target.dart';
import '../widgets/logout_button.dart';
import '../widgets/notification_bell_button.dart';
import '../widgets/notification_settings_section.dart';
import '../widgets/subscription_settings_section.dart';
import '../theme/app_design_tokens.dart';
import '../utils/action_feedback.dart';
import '../utils/staff_access.dart';
import 'login_page.dart';

// Predefined member type colors (must match requirements)
const List<Color> kMemberTypeColors = [
  Color(0xFFF08080),
  Color(0xFFF0A09F),
  Color(0xFFDEE0C2),
  Color(0xFFB7DF9C),
  Color(0xFF8CD6BA),
  Color(0xFF83A8C3),
];
const List<String> kMemberTypeColorHexes = [
  "#F08080",
  "#F0A09F",
  "#DEE0C2",
  "#B7DF9C",
  "#8CD6BA",
  "#83A8C3",
];

bool canManageBillingSettings(AuthState auth) {
  return (auth.role ?? '').trim() == 'admin';
}

class SettingsPage extends ConsumerWidget {
  const SettingsPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final loc = AppLocalizations.of(context);
    final auth = ref.watch(authProvider);
    final role = auth.role ?? '';
    final permissions = auth.permissions;
    final canManageSettings =
        role == 'admin' || permissions.contains('settings');
    final canManageBilling = canManageBillingSettings(auth);

    final tabs = <Tab>[
      const Tab(text: 'Hesabım'),
      const Tab(text: 'Şifre Değiştir'),
    ];
    // Setup requirement key per tab index (null for non-resource tabs); the
    // guided tour targets these sections and tracks which one is open.
    final tabRequirements = <String?>[null, null];
    final tabViews = <Widget>[
      const _AccountSection(),
      const _ChangePasswordSection(),
    ];

    if (canManageBilling) {
      tabs.add(Tab(text: loc?.translate('subscriptionTab') ?? 'Subscription'));
      tabViews.add(const SubscriptionSettingsSection());
      // Notification settings are admin-only (backend: authorizeRoles(['admin'])).
      // Instructors with the 'settings' permission must not see this tab.
      tabs.add(
        Tab(text: loc?.translate('notificationSettings') ?? 'Notifications'),
      );
      tabViews.add(const NotificationSettingsSection());
      tabRequirements.addAll([null, null]);
    }

    if (canManageSettings) {
      Tab sectionTab(String requirement, String label) => Tab(
        child: GuidedTourTarget(
          id: GuidedTourTargets.settingsSection(requirement),
          child: Text(label, softWrap: false, overflow: TextOverflow.fade),
        ),
      );
      tabs.addAll([
        sectionTab(
          'teachingUsers',
          loc?.translate('instructors') ?? 'Instructors',
        ),
        sectionTab(
          'lessonPackages',
          loc?.translate('lessonPackages') ?? 'Lesson Packages',
        ),
        sectionTab(
          'memberTypes',
          loc?.translate('memberType') ?? 'Member Types',
        ),
        sectionTab(
          'paymentMethods',
          loc?.translate('paymentMethods') ?? 'Payment Methods',
        ),
        sectionTab('salons', loc?.translate('salon') ?? 'Salons'),
        sectionTab('equipment', loc?.translate('equipment') ?? 'Equipment'),
      ]);
      tabRequirements.addAll([
        'teachingUsers',
        'lessonPackages',
        'memberTypes',
        'paymentMethods',
        'salons',
        'equipment',
      ]);

      tabViews.addAll([
        const _InstructorsSection(),
        const _LessonPackagesSection(),
        _MemberTypesSection(),
        const _PaymentMethodsSection(),
        const _SalonsSection(),
        const _EquipmentSection(),
      ]);
    }

    return DefaultTabController(
      length: tabs.length,
      child: Scaffold(
        backgroundColor: AppDesignTokens.backgroundPrimary,
        appBar: AppBar(
          automaticallyImplyLeading: false,
          toolbarHeight: 46,
          backgroundColor: AppDesignTokens.surface,
          foregroundColor: AppDesignTokens.textPrimary,
          iconTheme: const IconThemeData(color: AppDesignTokens.textPrimary),
          title: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              loc?.translate('settings') ?? 'Settings',
              style: AppTypography.sectionTitle,
              textAlign: TextAlign.left,
            ),
          ),
          actions: [
            NotificationBellButton(token: auth.token ?? ''),
            IconButton(
              style: AppButtonStyles.compactIcon,
              icon: const Icon(Icons.language),
              tooltip: loc?.translate('language') ?? 'Language',
              onPressed: () async {
                final selected = await showDialog<Locale>(
                  context: context,
                  builder: (context) => SimpleDialog(
                    backgroundColor: AppDesignTokens.surface,
                    title: Text(
                      loc?.translate('language') ?? 'Language',
                      style: AppTypography.sectionTitle,
                    ),
                    children: [
                      SimpleDialogOption(
                        onPressed: () =>
                            Navigator.pop(context, const Locale('en')),
                        child: Text(
                          loc?.translate('english') ?? 'English',
                          style: AppTypography.body,
                        ),
                      ),
                      SimpleDialogOption(
                        onPressed: () =>
                            Navigator.pop(context, const Locale('tr')),
                        child: Text(
                          loc?.translate('turkish') ?? 'Türkçe',
                          style: AppTypography.body,
                        ),
                      ),
                    ],
                  ),
                );
                if (selected != null) {
                  await ref.read(localeProvider.notifier).setLocale(selected);
                }
              },
            ),
            const Padding(
              padding: EdgeInsets.only(right: 8.0),
              child: LogoutButton(),
            ),
          ],
          elevation: 0,
        ),
        body: Column(
          children: [
            Material(
              color: AppDesignTokens.surface,
              child: _SettingsSectionSync(
                tabRequirements: tabRequirements,
                child: TabBar(
                  isScrollable: true,
                  labelColor: AppDesignTokens.textPrimary,
                  unselectedLabelColor: AppDesignTokens.textSecondary,
                  indicatorColor: AppDesignTokens.primaryAction,
                  labelStyle: AppTypography.label,
                  unselectedLabelStyle: AppTypography.label,
                  onTap: (index) {
                    final requirement = tabRequirements[index];
                    if (requirement != null) {
                      ref
                          .read(guidedTourControllerProvider.notifier)
                          .notifyTargetActivated(
                            GuidedTourTargets.settingsSection(requirement),
                          );
                    }
                  },
                  tabs: tabs,
                ),
              ),
            ),
            Expanded(child: TabBarView(children: tabViews)),
          ],
        ),
      ),
    );
  }
}

/// Publishes the open Settings section (also on swipes) so the guided tour
/// can skip "open this section" and resume correctly after forms close.
class _SettingsSectionSync extends ConsumerStatefulWidget {
  final List<String?> tabRequirements;
  final Widget child;
  const _SettingsSectionSync({
    required this.tabRequirements,
    required this.child,
  });

  @override
  ConsumerState<_SettingsSectionSync> createState() =>
      _SettingsSectionSyncState();
}

class _SettingsSectionSyncState extends ConsumerState<_SettingsSectionSync> {
  TabController? _controller;
  late final StateController<String?> _activeSection;

  @override
  void initState() {
    super.initState();
    _activeSection = ref.read(settingsActiveSectionProvider.notifier);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = DefaultTabController.of(context);
    if (!identical(controller, _controller)) {
      _controller?.removeListener(_publish);
      _controller = controller..addListener(_publish);
      WidgetsBinding.instance.addPostFrameCallback((_) => _publish());
    }
  }

  @override
  void didUpdateWidget(covariant _SettingsSectionSync oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tabRequirements != widget.tabRequirements) _publish();
  }

  void _publish() {
    if (!mounted) return;
    final index = _controller?.index;
    final requirement = index != null && index < widget.tabRequirements.length
        ? widget.tabRequirements[index]
        : null;
    if (_activeSection.state != requirement) _activeSection.state = requirement;
  }

  @override
  void dispose() {
    _controller?.removeListener(_publish);
    if (_activeSection.state != null) _activeSection.state = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _AccountSection extends ConsumerStatefulWidget {
  const _AccountSection();

  @override
  ConsumerState<_AccountSection> createState() => _AccountSectionState();
}

class _AccountSectionState extends ConsumerState<_AccountSection> {
  bool _isLoading = true;
  String? _error;
  Map<String, dynamic>? _profile;

  @override
  void initState() {
    super.initState();
    _fetchProfile();
  }

  Future<void> _invalidateSessionAndShowLogin() async {
    await ref.read(sessionLifecycleControllerProvider).logout();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginPage()),
      (route) => false,
    );
  }

  Future<void> _fetchProfile() async {
    final token = ref.read(authProvider).token;
    if (token == null || token.isEmpty) {
      await _invalidateSessionAndShowLogin();
      return;
    }

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final response = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/auth/me'),
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
      );

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) {
          if (!mounted) return;
          // Keep the in-memory session aligned with the server (the owner may
          // have changed this user's role/permissions since login).
          final refreshedRole = decoded['role']?.toString() ?? '';
          if (refreshedRole.trim().isNotEmpty) {
            await ref
                .read(authProvider.notifier)
                .applyRefreshedProfile(
                  role: refreshedRole,
                  assignedSalonIds: parseAssignedSalonIds(
                    decoded['assignedSalonIds'],
                  ),
                  permissions: parseStaffPermissions(decoded['permissions']),
                  isStudioOwner: parseStudioOwnerFlag(decoded['isStudioOwner']),
                );
          }
          if (!mounted) return;
          setState(() {
            _profile = decoded;
            _isLoading = false;
          });
        } else {
          if (!mounted) return;
          setState(() {
            _error = 'Kullanıcı bilgisi alınamadı';
            _isLoading = false;
          });
        }
      } else if (response.statusCode == 401) {
        await _invalidateSessionAndShowLogin();
      } else {
        if (!mounted) return;
        setState(() {
          _error = 'Kullanıcı bilgisi alınamadı';
          _isLoading = false;
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Kullanıcı bilgisi alınamadı';
        _isLoading = false;
      });
    }
  }

  String _formatRole(String rawRole) {
    if (rawRole == 'admin') return 'Yönetici';
    if (rawRole == 'instructor') return 'Eğitmen';
    return rawRole;
  }

  String _formatAssignedSalonNames(dynamic value, List<Salon> salons) {
    if (value is! List || value.isEmpty) return '-';

    final salonById = {for (final salon in salons) salon.id: salon.name};
    final names = value.map((id) {
      final parsedId = id is int ? id : int.tryParse(id.toString());
      if (parsedId == null) return 'Salon ID $id';
      return salonById[parsedId] ?? 'Salon ID $parsedId';
    }).toList();

    return names.join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final salons = ref.watch(salonsProvider).salons;
    final username = _profile?['username']?.toString() ?? '-';
    final rawRole = _profile?['role']?.toString() ?? '-';
    final role = _formatRole(rawRole);
    final assignedSalonNames = _formatAssignedSalonNames(
      _profile?['assignedSalonIds'],
      salons,
    );

    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _error!,
              style: AppTypography.body.copyWith(color: AppDesignTokens.error),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              style: AppButtonStyles.secondary,
              onPressed: _fetchProfile,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Tekrar Dene'),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _fetchProfile,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            color: AppDesignTokens.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: const BorderSide(color: AppDesignTokens.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Hesabım', style: AppTypography.sectionTitle),
                  const SizedBox(height: 12),
                  Text('Kullanıcı Adı: $username', style: AppTypography.body),
                  const SizedBox(height: 8),
                  Text('Rol: $role', style: AppTypography.body),
                  const SizedBox(height: 8),
                  Text(
                    'Atanan Salonlar: $assignedSalonNames',
                    style: AppTypography.body,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChangePasswordSection extends ConsumerStatefulWidget {
  const _ChangePasswordSection();

  @override
  ConsumerState<_ChangePasswordSection> createState() =>
      _ChangePasswordSectionState();
}

class _ChangePasswordSectionState
    extends ConsumerState<_ChangePasswordSection> {
  final _formKey = GlobalKey<FormState>();
  final _oldPasswordController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _isSubmitting = false;

  @override
  void dispose() {
    _oldPasswordController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    final token = ref.read(authProvider).token;
    if (token == null || token.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            actionFailureMessage(
              context,
              ActionFeedback.passwordChange,
              'no auth token',
            ),
          ),
        ),
      );
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      final response = await http.patch(
        Uri.parse('${ApiConfig.baseUrl}/auth/me/password'),
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'oldPassword': _oldPasswordController.text.trim(),
          'newPassword': _newPasswordController.text.trim(),
        }),
      );

      if (response.statusCode == 200 || response.statusCode == 204) {
        _oldPasswordController.clear();
        _newPasswordController.clear();
        _confirmPasswordController.clear();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              actionSuccessMessage(context, ActionFeedback.passwordChange),
            ),
          ),
        );
      } else {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              actionFailureMessage(context, ActionFeedback.passwordChange),
            ),
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            actionFailureMessage(context, ActionFeedback.passwordChange),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return DismissKeyboard(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Şifre Değiştir', style: AppTypography.sectionTitle),
              const SizedBox(height: 16),
              TextFormField(
                controller: _oldPasswordController,
                obscureText: true,
                decoration: _settingsInputDecoration('Mevcut Şifre'),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Bu alan zorunludur';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _newPasswordController,
                obscureText: true,
                decoration: _settingsInputDecoration('Yeni Şifre'),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Bu alan zorunludur';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _confirmPasswordController,
                obscureText: true,
                decoration: _settingsInputDecoration('Yeni Şifre Tekrar'),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Bu alan zorunludur';
                  }
                  if (value.trim() != _newPasswordController.text.trim()) {
                    return 'Yeni şifreler eşleşmiyor';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: AppButtonStyles.primary,
                  onPressed: _isSubmitting ? null : _submit,
                  child: _isSubmitting
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Güncelle'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

InputDecoration _settingsInputDecoration(String label) {
  return InputDecoration(
    labelText: label,
    labelStyle: AppTypography.label,
    filled: true,
    fillColor: AppDesignTokens.backgroundSecondary,
    border: const OutlineInputBorder(
      borderSide: BorderSide(color: AppDesignTokens.border),
    ),
    enabledBorder: const OutlineInputBorder(
      borderSide: BorderSide(color: AppDesignTokens.border),
    ),
    focusedBorder: const OutlineInputBorder(
      borderSide: BorderSide(color: AppDesignTokens.textPrimary),
    ),
  );
}

// Section classes moved to top-level (outside SettingsPage)
// ---
// class ends here

// The following are minimal placeholder widgets for each section.
// Replace with your actual implementations as needed.

class _InstructorsSection extends ConsumerWidget {
  const _InstructorsSection();

  String _formatFee(double value) {
    if (value == value.roundToDouble()) {
      return value.toInt().toString();
    }
    return value.toStringAsFixed(2);
  }

  @override
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final loc = AppLocalizations.of(context);
    final instructorsState = ref.watch(instructorsProvider);
    final instructorsNotifier = ref.read(instructorsProvider.notifier);
    final salonsState = ref.watch(salonsProvider);
    final access = StaffAccess.resolve(
      ref.watch(authProvider),
      instructorsState.instructors,
    );

    // Only run fetchInstructors after first build, once per widget lifecycle
    // ignore: use_build_context_synchronously
    if (!instructorsState.isLoading && instructorsState.instructors.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (instructorsNotifier.mounted &&
            ref.read(instructorsProvider).instructors.isEmpty &&
            !ref.read(instructorsProvider).isLoading) {
          instructorsNotifier.fetchInstructors();
        }
      });
    }

    return Stack(
      children: [
        Column(
          children: [
            if (instructorsState.isLoading) const LinearProgressIndicator(),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async => instructorsNotifier.fetchInstructors(),
                child: ListView.builder(
                  padding: const EdgeInsets.only(bottom: 120),
                  itemCount: instructorsState.instructors.length,
                  itemBuilder: (context, index) {
                    final instructor = instructorsState.instructors[index];
                    print(
                      '[SettingsPage] instructor.permissions for \\${instructor.username}: \\${instructor.permissions}',
                    );
                    final assignedSalons = salonsState.salons
                        .where(
                          (s) => instructor.assignedSalonIds.contains(s.id),
                        )
                        .map((s) => s.name)
                        .join(', ');
                    final isOwnerAccount = access.isOwnerAccount(instructor);
                    final roleBadge = isOwnerAccount
                        ? (loc?.translate('staffOwnerBadge') ?? 'Stüdyo Sahibi')
                        : instructor.isAdmin
                        ? (loc?.translate('staffAdminBadge') ?? 'Yönetici')
                        : null;
                    final canEdit = access.canEditStaff(instructor);
                    final canResetPassword = access.canResetStaffPassword(
                      instructor,
                    );
                    final canDelete = access.canDeleteStaff(instructor);
                    final canEditOwnerFees = access.canEditOwnerFees(
                      instructor,
                    );
                    return Card(
                      color: AppDesignTokens.surface,
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: const BorderSide(color: AppDesignTokens.border),
                      ),
                      child: ListTile(
                        title: Row(
                          children: [
                            Flexible(
                              child: Text(
                                instructor.username,
                                style: AppTypography.cardTitle,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (roleBadge != null) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: AppDesignTokens.backgroundSecondary,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: AppDesignTokens.border,
                                  ),
                                ),
                                child: Text(
                                  roleBadge,
                                  style: AppTypography.label,
                                ),
                              ),
                            ],
                          ],
                        ),
                        subtitle: Text(
                          'Salonlar: $assignedSalons\nGrup: ${_formatFee(instructor.groupSessionFee)} | Bireysel: ${_formatFee(instructor.individualSessionFee)}',
                          style: AppTypography.caption,
                        ),
                        isThreeLine: false,
                        // Owner account: fee-only edit, and only for the owner
                        // (backend rejects everything else with 403/400).
                        // Admin accounts: role changes/deletion are owner-only;
                        // ordinary instructors never manage admin accounts.
                        trailing: isOwnerAccount
                            ? (canEditOwnerFees
                                  ? IconButton(
                                      style: AppButtonStyles.compactIcon,
                                      icon: const Icon(Icons.payments_outlined),
                                      tooltip:
                                          loc?.translate(
                                            'editInstructorFees',
                                          ) ??
                                          'Eğitmen Ücretlerini Düzenle',
                                      onPressed: () {
                                        _showInstructorFeesDialog(
                                          context,
                                          ref,
                                          instructor: instructor,
                                        );
                                      },
                                    )
                                  : null)
                            : (!canEdit && !canResetPassword && !canDelete)
                            ? null
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (canEdit)
                                    IconButton(
                                      style: AppButtonStyles.compactIcon,
                                      icon: const Icon(AppIcons.edit),
                                      onPressed: () {
                                        showStaffMemberDialog(
                                          context,
                                          ref,
                                          salonsState.salons,
                                          instructor: instructor,
                                          access: access,
                                        );
                                      },
                                    ),
                                  if (canResetPassword)
                                    IconButton(
                                      style: AppButtonStyles.compactIcon,
                                      icon: const Icon(Icons.lock_reset),
                                      tooltip:
                                          loc?.translate(
                                            'resetInstructorPassword',
                                          ) ??
                                          'Reset Password',
                                      onPressed: () {
                                        _showResetInstructorPasswordDialog(
                                          context,
                                          ref,
                                          instructor: instructor,
                                        );
                                      },
                                    ),
                                  if (canDelete)
                                    IconButton(
                                      color: AppDesignTokens.destructive,
                                      icon: const Icon(AppIcons.delete),
                                      onPressed: () async {
                                        final confirmed = await showDialog<bool>(
                                          context: context,
                                          builder: (context) => AlertDialog(
                                            backgroundColor:
                                                AppDesignTokens.surface,
                                            title: const Text(
                                              'Delete Instructor',
                                              style: AppTypography.sectionTitle,
                                            ),
                                            content: const Text(
                                              'Are you sure you want to delete this instructor?',
                                              style: AppTypography.body,
                                            ),
                                            actions: [
                                              OutlinedButton.icon(
                                                style:
                                                    AppButtonStyles.secondary,
                                                onPressed: () => Navigator.pop(
                                                  context,
                                                  false,
                                                ),
                                                icon: const Icon(
                                                  AppIcons.close,
                                                  size: 18,
                                                ),
                                                label: const Text('Cancel'),
                                              ),
                                              ElevatedButton.icon(
                                                style:
                                                    AppButtonStyles.destructive,
                                                onPressed: () => Navigator.pop(
                                                  context,
                                                  true,
                                                ),
                                                icon: const Icon(
                                                  AppIcons.delete,
                                                  size: 18,
                                                ),
                                                label: const Text('Delete'),
                                              ),
                                            ],
                                          ),
                                        );
                                        if (confirmed == true) {
                                          final token = await ref
                                              .read(
                                                instructorsProvider.notifier,
                                              )
                                              .getToken();
                                          if (token == null) {
                                            if (context.mounted) {
                                              ScaffoldMessenger.of(
                                                context,
                                              ).showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    actionFailureMessage(
                                                      context,
                                                      ActionFeedback
                                                          .instructorDelete,
                                                      'no auth token',
                                                    ),
                                                  ),
                                                  backgroundColor: Colors.red,
                                                ),
                                              );
                                            }
                                            return;
                                          }
                                          await ref
                                              .read(
                                                instructorsProvider.notifier,
                                              )
                                              .deleteInstructor(
                                                token,
                                                instructor.id,
                                              );
                                          final err = ref
                                              .read(instructorsProvider)
                                              .error;
                                          if (err == null) {
                                            if (context.mounted) {
                                              ScaffoldMessenger.of(
                                                context,
                                              ).showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    actionSuccessMessage(
                                                      context,
                                                      ActionFeedback
                                                          .instructorDelete,
                                                    ),
                                                  ),
                                                ),
                                              );
                                            }
                                          } else {
                                            if (context.mounted) {
                                              ScaffoldMessenger.of(
                                                context,
                                              ).showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    actionFailureMessage(
                                                      context,
                                                      ActionFeedback
                                                          .instructorDelete,
                                                      err,
                                                    ),
                                                  ),
                                                  backgroundColor: Colors.red,
                                                ),
                                              );
                                            }
                                          }
                                        }
                                      },
                                    ),
                                ],
                              ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
        Positioned(
          bottom: 16,
          right: 16,
          child: GuidedTourTarget(
            id: GuidedTourTargets.settingsAdd('teachingUsers'),
            child: FloatingActionButton(
              backgroundColor: AppDesignTokens.primaryAction,
              foregroundColor: AppDesignTokens.primaryActionForeground,
              key: const ValueKey('addInstructorFab'),
              onPressed: () => showStaffMemberDialog(
                context,
                ref,
                salonsState.salons,
                access: access,
              ),
              child: const Icon(AppIcons.create),
              tooltip: 'Eğitmen Ekle',
            ),
          ),
        ),
      ],
    );
  }
}

const List<Map<String, String>> kInstructorPermissionOptions = [
  {'key': 'members', 'label': 'Üyeler'},
  {'key': 'reservations', 'label': 'Rezervasyonlar'},
  {'key': 'payments', 'label': 'Ödemeler'},
  {'key': 'attendances', 'label': 'Yoklamalar'},
  {'key': 'reports', 'label': 'Raporlar'},
  {'key': 'settings', 'label': 'Ayarlar'},
];

// Helper for Turkish label to key normalization
String? permissionLabelToKey(String label) {
  for (final opt in kInstructorPermissionOptions) {
    if (opt['label'] == label) return opt['key'];
  }
  return null;
}

final Set<String> kValidPermissionKeys = {
  'members',
  'reservations',
  'payments',
  'attendances',
  'reports',
  'settings',
};

/// Staff create/edit dialog. The "Yönetici (Admin)" toggle is only rendered
/// when [access] belongs to the studio owner; everyone else keeps the stored
/// role untouched.
void showStaffMemberDialog(
  BuildContext context,
  WidgetRef ref,
  List<Salon> salons, {
  model.Instructor? instructor,
  required StaffAccess access,
}) {
  final loc = AppLocalizations.of(context);
  final formKey = GlobalKey<FormState>();
  final usernameController = TextEditingController(
    text: instructor?.username ?? '',
  );
  final passwordController = TextEditingController();
  final groupSessionFeeController = TextEditingController(
    text: (instructor != null && instructor.groupSessionFee > 0)
        ? instructor.groupSessionFee.toString()
        : '',
  );
  final individualSessionFeeController = TextEditingController(
    text: (instructor != null && instructor.individualSessionFee > 0)
        ? instructor.individualSessionFee.toString()
        : '',
  );
  List<int> selectedSalonIds = List<int>.from(
    instructor?.assignedSalonIds ?? [],
  );
  // Normalize any Turkish label to key for old instructors
  List<String> permissions = List<String>.from(instructor?.permissions ?? []);
  permissions = permissions
      .map(
        (p) => kValidPermissionKeys.contains(p)
            ? p
            : (permissionLabelToKey(p) ?? p),
      )
      .toList();
  final isEdit = instructor != null;
  // The stored role is always preserved; only the owner may change it.
  final canToggleAdmin = access.canToggleAdminRole;
  bool isAdminRole = instructor?.isAdmin ?? false;

  showDialog(
    context: context,
    builder: (context) {
      return AlertDialog(
        backgroundColor: AppDesignTokens.surface,
        title: Text(
          isEdit ? 'Eğitmeni Düzenle' : 'Eğitmen Ekle',
          style: AppTypography.sectionTitle,
        ),
        content: Form(
          key: formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: usernameController,
                  decoration: _settingsInputDecoration('Kullanıcı Adı'),
                  validator: (v) =>
                      v == null || v.trim().isEmpty ? 'Enter username' : null,
                ),
                if (!isEdit) ...[
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: passwordController,
                    decoration: _settingsInputDecoration('Şifre'),
                    obscureText: true,
                    validator: (v) =>
                        v == null || v.trim().isEmpty ? 'Enter password' : null,
                  ),
                ],
                if (canToggleAdmin) ...[
                  const SizedBox(height: 8),
                  SwitchListTile.adaptive(
                    key: const ValueKey('staffAdminToggle'),
                    value: isAdminRole,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      loc?.translate('staffAdminToggle') ?? 'Yönetici (Admin)',
                      style: AppTypography.bodyStrong,
                    ),
                    subtitle: Text(
                      loc?.translate('staffAdminToggleDescription') ??
                          'Tüm operasyonel yetkilere sahip olur. Ders vermeye devam eder, seans ücretleri tanımlanır ve eğitmen seçiminde görünür.',
                      style: AppTypography.caption,
                    ),
                    onChanged: (value) {
                      isAdminRole = value;
                      (context as Element).markNeedsBuild();
                    },
                  ),
                ],
                const SizedBox(height: 16),
                TextFormField(
                  controller: groupSessionFeeController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: _settingsInputDecoration('Grup Seans Ücreti'),
                  validator: (v) {
                    final input = v?.trim() ?? '';
                    if (input.isEmpty) return null;
                    final fee = double.tryParse(input);
                    if (fee == null) return 'Geçerli bir sayı girin';
                    if (fee < 0) return 'Negatif olamaz';
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: individualSessionFeeController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: _settingsInputDecoration('Bireysel Seans Ücreti'),
                  validator: (v) {
                    final input = v?.trim() ?? '';
                    if (input.isEmpty) return null;
                    final fee = double.tryParse(input);
                    if (fee == null) return 'Geçerli bir sayı girin';
                    if (fee < 0) return 'Negatif olamaz';
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Atanan Salonlar',
                    style: AppTypography.bodyStrong,
                  ),
                ),
                ...salons.map(
                  (salon) => CheckboxListTile(
                    value: selectedSalonIds.contains(salon.id),
                    title: Text(
                      '${salon.name} (${salon.type})',
                      style: AppTypography.body,
                    ),
                    onChanged: (checked) {
                      if (checked == true) {
                        if (!selectedSalonIds.contains(salon.id))
                          selectedSalonIds.add(salon.id);
                      } else {
                        selectedSalonIds.remove(salon.id);
                      }
                      // Force rebuild
                      (context as Element).markNeedsBuild();
                    },
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                  ),
                ),
                const SizedBox(height: 16),
                if (isAdminRole)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      loc?.translate('staffAdminPermissionsNote') ??
                          'Yöneticiler tüm sayfalara erişir; yetki seçimi gerekmez.',
                      style: AppTypography.caption,
                    ),
                  )
                else ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Yetkiler', style: AppTypography.bodyStrong),
                  ),
                  ...kInstructorPermissionOptions.map(
                    (opt) => CheckboxListTile(
                      value: permissions.contains(opt['key']),
                      title: Text(
                        opt['label'] ?? opt['key']!,
                        style: AppTypography.body,
                      ),
                      onChanged: (checked) {
                        final key = opt['key']!;
                        if (checked == true) {
                          if (!permissions.contains(key)) permissions.add(key);
                        } else {
                          permissions.remove(key);
                        }
                        (context as Element).markNeedsBuild();
                      },
                      controlAffinity: ListTileControlAffinity.leading,
                      dense: true,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          OutlinedButton.icon(
            style: AppButtonStyles.secondary,
            onPressed: () => Navigator.pop(context),
            icon: const Icon(AppIcons.close, size: 18),
            label: const Text('İptal'),
          ),
          ElevatedButton.icon(
            style: AppButtonStyles.primary,
            onPressed: () async {
              try {
                if (!formKey.currentState!.validate()) return;
                // Admins bypass page permissions and may teach without a
                // salon assignment; instructors still need both.
                if (!isAdminRole && selectedSalonIds.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        AppLocalizations.of(
                              context,
                            )?.translate('selectAtLeastOneSalon') ??
                            'Please select at least one salon.',
                      ),
                    ),
                  );
                  return;
                }
                if (!isAdminRole && permissions.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        AppLocalizations.of(
                              context,
                            )?.translate('selectAtLeastOnePermission') ??
                            'Please select at least one permission.',
                      ),
                    ),
                  );
                  return;
                }
                final instructorsNotifier = ref.read(
                  instructorsProvider.notifier,
                );
                // Deduplicate and filter permissions to only valid keys
                final normalizedPermissions = permissions
                    .map(
                      (p) => kValidPermissionKeys.contains(p)
                          ? p
                          : (permissionLabelToKey(p) ?? p),
                    )
                    .where((p) => kValidPermissionKeys.contains(p))
                    .toSet()
                    .toList();
                print(
                  '[Instructor] normalized selected permission keys: $normalizedPermissions',
                );
                final groupSessionFee =
                    double.tryParse(groupSessionFeeController.text.trim()) ?? 0;
                final individualSessionFee =
                    double.tryParse(
                      individualSessionFeeController.text.trim(),
                    ) ??
                    0;
                final newInstructor = model.Instructor(
                  id: isEdit ? instructor.id : '',
                  username: usernameController.text.trim(),
                  password: passwordController.text.trim(),
                  assignedSalonIds: selectedSalonIds,
                  permissions: normalizedPermissions,
                  groupSessionFee: groupSessionFee,
                  individualSessionFee: individualSessionFee,
                  // Non-owners cannot change roles: keep the stored role on
                  // edit and always create instructors.
                  role: canToggleAdmin
                      ? (isAdminRole ? kStaffRoleAdmin : kStaffRoleInstructor)
                      : (instructor?.role ?? kStaffRoleInstructor),
                );
                if (isEdit) {
                  await instructorsNotifier.updateInstructor(
                    newInstructor,
                    includeRole: canToggleAdmin,
                  );
                } else {
                  await instructorsNotifier.addInstructor(newInstructor);
                }
                final err = ref.read(instructorsProvider).error;
                // Log backend response body runtime types
                final resp = ref.read(instructorsProvider).instructors;
                print(
                  'Instructor backend response type: ' +
                      resp.runtimeType.toString(),
                );
                for (var i = 0; i < resp.length; i++) {
                  print(
                    'Instructor backend response[' +
                        i.toString() +
                        '] type: ' +
                        resp[i].runtimeType.toString(),
                  );
                }
                if (err == null) {
                  if (context.mounted) {
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          actionSuccessMessage(
                            context,
                            isEdit
                                ? ActionFeedback.instructorUpdate
                                : ActionFeedback.instructorCreate,
                          ),
                        ),
                      ),
                    );
                  }
                } else {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          actionFailureMessage(
                            context,
                            isEdit
                                ? ActionFeedback.instructorUpdate
                                : ActionFeedback.instructorCreate,
                            err,
                          ),
                        ),
                        backgroundColor: Colors.red,
                      ),
                    );
                  }
                }
              } catch (e, stack) {
                print('EXCEPTION in Instructor create: ' + e.toString());
                print('STACKTRACE in Instructor create: ' + stack.toString());
                print('FILE: settings_page.dart (Instructor create)');
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        actionFailureMessage(
                          context,
                          isEdit
                              ? ActionFeedback.instructorUpdate
                              : ActionFeedback.instructorCreate,
                          e,
                        ),
                      ),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              }
            },
            icon: const Icon(AppIcons.save, size: 18),
            label: Text(isEdit ? 'Kaydet' : 'Ekle'),
          ),
        ],
      );
    },
  );
}

void _showResetInstructorPasswordDialog(
  BuildContext context,
  WidgetRef ref, {
  required model.Instructor instructor,
}) {
  final loc = AppLocalizations.of(context);
  final formKey = GlobalKey<FormState>();
  final newPasswordController = TextEditingController();
  final confirmPasswordController = TextEditingController();
  bool obscureNew = true;
  bool obscureConfirm = true;
  bool isSubmitting = false;

  showDialog(
    context: context,
    builder: (context) {
      return StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: AppDesignTokens.surface,
            title: Text(
              loc?.translate('resetInstructorPassword') ?? 'Reset Password',
              style: AppTypography.sectionTitle,
            ),
            content: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(instructor.username, style: AppTypography.bodyStrong),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: newPasswordController,
                      obscureText: obscureNew,
                      decoration:
                          _settingsInputDecoration(
                            loc?.translate('newPassword') ?? 'New Password',
                          ).copyWith(
                            suffixIcon: IconButton(
                              icon: Icon(
                                obscureNew
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                              ),
                              onPressed: () => setDialogState(
                                () => obscureNew = !obscureNew,
                              ),
                            ),
                          ),
                      validator: (v) {
                        final value = (v ?? '').trim();
                        if (value.length < 6) {
                          return loc?.translate('passwordMinLength') ??
                              'Password must be at least 6 characters';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: confirmPasswordController,
                      obscureText: obscureConfirm,
                      decoration:
                          _settingsInputDecoration(
                            loc?.translate('confirmPassword') ??
                                'Confirm Password',
                          ).copyWith(
                            suffixIcon: IconButton(
                              icon: Icon(
                                obscureConfirm
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                              ),
                              onPressed: () => setDialogState(
                                () => obscureConfirm = !obscureConfirm,
                              ),
                            ),
                          ),
                      validator: (v) {
                        final value = (v ?? '').trim();
                        if (value != newPasswordController.text.trim()) {
                          return loc?.translate('confirmPasswordMismatch') ??
                              'Passwords do not match';
                        }
                        return null;
                      },
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              OutlinedButton.icon(
                style: AppButtonStyles.secondary,
                onPressed: isSubmitting ? null : () => Navigator.pop(context),
                icon: const Icon(AppIcons.close, size: 18),
                label: Text(loc?.translate('cancel') ?? 'İptal'),
              ),
              ElevatedButton.icon(
                style: AppButtonStyles.primary,
                onPressed: isSubmitting
                    ? null
                    : () async {
                        if (!formKey.currentState!.validate()) return;
                        setDialogState(() => isSubmitting = true);
                        await ref
                            .read(instructorsProvider.notifier)
                            .resetInstructorPassword(
                              instructorId: instructor.id,
                              newPassword: newPasswordController.text.trim(),
                              role: instructor.role,
                            );
                        final err = ref.read(instructorsProvider).error;
                        setDialogState(() => isSubmitting = false);
                        if (err == null) {
                          if (context.mounted) {
                            Navigator.pop(context);
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  actionSuccessMessage(
                                    context,
                                    ActionFeedback.instructorPasswordUpdate,
                                  ),
                                ),
                              ),
                            );
                          }
                        } else {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  actionFailureMessage(
                                    context,
                                    ActionFeedback.instructorPasswordUpdate,
                                    err,
                                  ),
                                ),
                                backgroundColor: Colors.red,
                              ),
                            );
                          }
                        }
                      },
                icon: isSubmitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(AppIcons.save, size: 18),
                label: Text(loc?.translate('save') ?? 'Kaydet'),
              ),
            ],
          );
        },
      );
    },
  );
}

void _showInstructorFeesDialog(
  BuildContext context,
  WidgetRef ref, {
  required model.Instructor instructor,
}) {
  final loc = AppLocalizations.of(context);
  final formKey = GlobalKey<FormState>();
  final groupSessionFeeController = TextEditingController(
    text: instructor.groupSessionFee.toString(),
  );
  final individualSessionFeeController = TextEditingController(
    text: instructor.individualSessionFee.toString(),
  );
  bool isSubmitting = false;

  String? validateFee(String? value) {
    final input = (value ?? '').trim();
    if (input.isEmpty) return 'Geçerli bir sayı girin';
    final fee = double.tryParse(input);
    if (fee == null) return 'Geçerli bir sayı girin';
    if (fee < 0) return 'Negatif olamaz';
    return null;
  }

  showDialog(
    context: context,
    builder: (context) {
      return StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: AppDesignTokens.surface,
            title: Text(
              loc?.translate('editInstructorFees') ??
                  'Eğitmen Ücretlerini Düzenle',
              style: AppTypography.sectionTitle,
            ),
            content: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(instructor.username, style: AppTypography.bodyStrong),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: groupSessionFeeController,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: _settingsInputDecoration(
                        loc?.translate('groupSessionFee') ??
                            'Grup Seans Ücreti',
                      ),
                      validator: validateFee,
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: individualSessionFeeController,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: _settingsInputDecoration(
                        loc?.translate('individualSessionFee') ??
                            'Bireysel Seans Ücreti',
                      ),
                      validator: validateFee,
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              OutlinedButton.icon(
                style: AppButtonStyles.secondary,
                onPressed: isSubmitting ? null : () => Navigator.pop(context),
                icon: const Icon(AppIcons.close, size: 18),
                label: Text(loc?.translate('cancel') ?? 'İptal'),
              ),
              ElevatedButton.icon(
                style: AppButtonStyles.primary,
                onPressed: isSubmitting
                    ? null
                    : () async {
                        if (!formKey.currentState!.validate()) return;
                        setDialogState(() => isSubmitting = true);
                        await ref
                            .read(instructorsProvider.notifier)
                            .updateInstructorFees(
                              instructorId: instructor.id,
                              groupSessionFee:
                                  double.tryParse(
                                    groupSessionFeeController.text.trim(),
                                  ) ??
                                  0,
                              individualSessionFee:
                                  double.tryParse(
                                    individualSessionFeeController.text.trim(),
                                  ) ??
                                  0,
                            );
                        final err = ref.read(instructorsProvider).error;
                        setDialogState(() => isSubmitting = false);
                        if (err == null) {
                          if (context.mounted) {
                            Navigator.pop(context);
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  actionSuccessMessage(
                                    context,
                                    ActionFeedback.instructorFeesUpdate,
                                  ),
                                ),
                              ),
                            );
                          }
                        } else {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  actionFailureMessage(
                                    context,
                                    ActionFeedback.instructorFeesUpdate,
                                    err,
                                  ),
                                ),
                                backgroundColor: Colors.red,
                              ),
                            );
                          }
                        }
                      },
                icon: isSubmitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(AppIcons.save, size: 18),
                label: Text(loc?.translate('save') ?? 'Kaydet'),
              ),
            ],
          );
        },
      );
    },
  );
}

class _LessonPackagesSection extends ConsumerWidget {
  const _LessonPackagesSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lessonPackagesState = ref.watch(lessonPackagesProvider);
    final lessonPackagesNotifier = ref.read(lessonPackagesProvider.notifier);

    return Stack(
      children: [
        Column(
          children: [
            if (lessonPackagesState.isLoading) const LinearProgressIndicator(),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async =>
                    lessonPackagesNotifier.fetchLessonPackages(),
                child: ListView.builder(
                  padding: const EdgeInsets.only(bottom: 120),
                  itemCount: lessonPackagesState.lessonPackages.length,
                  itemBuilder: (context, index) {
                    final pkg = lessonPackagesState.lessonPackages[index];
                    return Card(
                      color: AppDesignTokens.surface,
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: const BorderSide(color: AppDesignTokens.border),
                      ),
                      child: ListTile(
                        title: Text(pkg.name, style: AppTypography.cardTitle),
                        subtitle: Text(
                          'Ders: ${pkg.lessonCount}',
                          style: AppTypography.caption,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '₺${pkg.price.toStringAsFixed(2)}',
                              style: AppTypography.bodyStrong,
                            ),
                            IconButton(
                              style: AppButtonStyles.compactIcon,
                              icon: const Icon(AppIcons.edit),
                              onPressed: () {
                                _showLessonPackageDialog(
                                  context,
                                  ref,
                                  pkg: pkg,
                                );
                              },
                            ),
                            IconButton(
                              color: AppDesignTokens.destructive,
                              icon: const Icon(AppIcons.delete),
                              onPressed: () async {
                                final confirmed = await showDialog<bool>(
                                  context: context,
                                  builder: (context) => AlertDialog(
                                    backgroundColor: AppDesignTokens.surface,
                                    title: const Text(
                                      'Sil',
                                      style: AppTypography.sectionTitle,
                                    ),
                                    content: const Text(
                                      'Silmek istediğinize emin misiniz?',
                                      style: AppTypography.body,
                                    ),
                                    actions: [
                                      OutlinedButton.icon(
                                        style: AppButtonStyles.secondary,
                                        onPressed: () =>
                                            Navigator.pop(context, false),
                                        icon: const Icon(
                                          AppIcons.close,
                                          size: 18,
                                        ),
                                        label: const Text('İptal'),
                                      ),
                                      ElevatedButton.icon(
                                        style: AppButtonStyles.destructive,
                                        onPressed: () =>
                                            Navigator.pop(context, true),
                                        icon: const Icon(
                                          AppIcons.delete,
                                          size: 18,
                                        ),
                                        label: const Text('Sil'),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed != true) return;
                                print("DELETE TRIGGERED ID: ${pkg.id}");
                                final token = await ref
                                    .read(lessonPackagesProvider.notifier)
                                    .getToken();
                                if (token == null) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          actionFailureMessage(
                                            context,
                                            ActionFeedback.lessonPackageDelete,
                                            'no auth token',
                                          ),
                                        ),
                                        backgroundColor: Colors.red,
                                      ),
                                    );
                                  }
                                  return;
                                }
                                await ref
                                    .read(lessonPackagesProvider.notifier)
                                    .deleteLessonPackage(token, pkg.id);
                                final err = ref
                                    .read(lessonPackagesProvider)
                                    .error;
                                if (err == null) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          actionSuccessMessage(
                                            context,
                                            ActionFeedback.lessonPackageDelete,
                                          ),
                                        ),
                                      ),
                                    );
                                  }
                                } else {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          actionFailureMessage(
                                            context,
                                            ActionFeedback.lessonPackageDelete,
                                            err,
                                          ),
                                        ),
                                        backgroundColor: Colors.red,
                                      ),
                                    );
                                  }
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
        Positioned(
          bottom: 16,
          right: 16,
          child: GuidedTourTarget(
            id: GuidedTourTargets.settingsAdd('lessonPackages'),
            child: FloatingActionButton(
              backgroundColor: AppDesignTokens.primaryAction,
              foregroundColor: AppDesignTokens.primaryActionForeground,
              key: const ValueKey('addLessonPackageFab'),
              onPressed: () => _showLessonPackageDialog(context, ref),
              child: const Icon(AppIcons.create),
              tooltip: 'Ders Paketi Ekle',
            ),
          ),
        ),
      ],
    );
  }
}

void _showLessonPackageDialog(
  BuildContext context,
  WidgetRef ref, {
  model_lesson.LessonPackage? pkg,
}) {
  final formKey = GlobalKey<FormState>();
  final nameController = TextEditingController(text: pkg?.name ?? '');
  final lessonCountController = TextEditingController(
    text: pkg?.lessonCount.toString() ?? '',
  );
  final priceController = TextEditingController(
    text: pkg != null ? pkg.price.toStringAsFixed(2) : '',
  );
  final isEdit = pkg != null;

  showDialog(
    context: context,
    builder: (context) {
      return AlertDialog(
        backgroundColor: AppDesignTokens.surface,
        title: Text(
          isEdit ? 'Ders Paketini Düzenle' : 'Ders Paketi Ekle',
          style: AppTypography.sectionTitle,
        ),
        content: Form(
          key: formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: nameController,
                  decoration: _settingsInputDecoration('İsim'),
                  validator: (v) =>
                      v == null || v.trim().isEmpty ? 'Enter name' : null,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: lessonCountController,
                  decoration: _settingsInputDecoration('Ders Sayısı'),
                  keyboardType: TextInputType.number,
                  validator: (v) {
                    final n = int.tryParse(v ?? '');
                    if (n == null || n <= 0)
                      return 'Enter a valid lesson count';
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: priceController,
                  decoration: _settingsInputDecoration(
                    'Fiyat',
                  ).copyWith(prefixText: '₺', prefixStyle: AppTypography.body),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  validator: (v) {
                    final d = double.tryParse(v?.replaceAll(',', '.') ?? '');
                    if (d == null || d < 0) return 'Enter a valid price';
                    return null;
                  },
                ),
              ],
            ),
          ),
        ),
        actions: [
          OutlinedButton.icon(
            style: AppButtonStyles.secondary,
            onPressed: () => Navigator.pop(context),
            icon: const Icon(AppIcons.close, size: 18),
            label: const Text('İptal'),
          ),
          ElevatedButton.icon(
            style: AppButtonStyles.primary,
            onPressed: () async {
              try {
                if (!formKey.currentState!.validate()) return;
                final lessonPackagesNotifier = ref.read(
                  lessonPackagesProvider.notifier,
                );
                final lessonCountVal = int.parse(
                  lessonCountController.text.trim(),
                );
                final priceVal = int.parse(
                  priceController.text
                      .trim()
                      .replaceAll('₺', '')
                      .replaceAll(',', '')
                      .split('.')
                      .first,
                );
                // Debug: print runtime types for all request body fields
                print(
                  'LessonPackage.name runtimeType: ' +
                      nameController.text.trim().runtimeType.toString(),
                );
                print(
                  'LessonPackage.lessonCount runtimeType: ' +
                      lessonCountVal.runtimeType.toString(),
                );
                print(
                  'LessonPackage.price runtimeType: ' +
                      priceVal.runtimeType.toString(),
                );
                final newPkg = model_lesson.LessonPackage(
                  id: isEdit ? pkg.id : '',
                  name: nameController.text.trim(),
                  lessonCount: lessonCountVal,
                  price: priceVal,
                );
                print(
                  'LessonPackage dialog final request body: ' +
                      newPkg.toJson().toString(),
                );
                if (isEdit) {
                  await lessonPackagesNotifier.updateLessonPackage(newPkg);
                } else {
                  await lessonPackagesNotifier.addLessonPackage(newPkg);
                }
                // Wait for provider to finish loading and list to refresh
                while (ref.read(lessonPackagesProvider).isLoading) {
                  await Future.delayed(const Duration(milliseconds: 50));
                }
                // Log backend response body runtime types
                final resp = ref.read(lessonPackagesProvider).lessonPackages;
                print(
                  'LessonPackage backend response type: ' +
                      resp.runtimeType.toString(),
                );
                for (var i = 0; i < resp.length; i++) {
                  print(
                    'LessonPackage backend response[' +
                        i.toString() +
                        '] type: ' +
                        resp[i].runtimeType.toString(),
                  );
                }
                final err = ref.read(lessonPackagesProvider).error;
                if (err == null) {
                  if (context.mounted) {
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          actionSuccessMessage(
                            context,
                            isEdit
                                ? ActionFeedback.lessonPackageUpdate
                                : ActionFeedback.lessonPackageCreate,
                          ),
                        ),
                      ),
                    );
                  }
                } else {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          actionFailureMessage(
                            context,
                            isEdit
                                ? ActionFeedback.lessonPackageUpdate
                                : ActionFeedback.lessonPackageCreate,
                            err,
                          ),
                        ),
                        backgroundColor: Colors.red,
                      ),
                    );
                  }
                }
              } catch (e, stack) {
                print('EXCEPTION in LessonPackage create: ' + e.toString());
                print(
                  'STACKTRACE in LessonPackage create: ' + stack.toString(),
                );
                print('FILE: settings_page.dart (LessonPackage create)');
                print('FINAL request body:');
                print('  name: ' + nameController.text.trim().toString());
                int? lessonCountVal;
                int? priceVal;
                try {
                  lessonCountVal = int.tryParse(
                    lessonCountController.text.trim(),
                  );
                } catch (_) {}
                try {
                  priceVal = int.tryParse(
                    priceController.text
                        .trim()
                        .replaceAll('₺', '')
                        .replaceAll(',', '')
                        .split('.')
                        .first,
                  );
                } catch (_) {}
                print(
                  '  lessonCount: ' +
                      (lessonCountVal?.toString() ?? 'null') +
                      ' type: ' +
                      (lessonCountVal?.runtimeType.toString() ?? 'null'),
                );
                print(
                  '  price: ' +
                      (priceVal?.toString() ?? 'null') +
                      ' type: ' +
                      (priceVal?.runtimeType.toString() ?? 'null'),
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        actionFailureMessage(
                          context,
                          isEdit
                              ? ActionFeedback.lessonPackageUpdate
                              : ActionFeedback.lessonPackageCreate,
                          e,
                        ),
                      ),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              }
            },
            icon: const Icon(AppIcons.save, size: 18),
            label: Text(isEdit ? 'Kaydet' : 'Ekle'),
          ),
        ],
      );
    },
  );
}

class _MemberTypesSection extends ConsumerWidget {
  const _MemberTypesSection();

  // One-time migration flag (in-memory for session)
  static bool _migrationDone = false;

  String _sessionTypeLabel(String sessionType) {
    return sessionType == 'individual' ? 'Bireysel' : 'Grup';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final memberTypesState = ref.watch(member_types.memberTypesProvider);
    final memberTypesNotifier = ref.read(
      member_types.memberTypesProvider.notifier,
    );

    // One-time migration for old member type colors
    if (!_migrationDone && memberTypesState.memberTypes.isNotEmpty) {
      // Map of old hex (uppercase) to new hex
      const oldToNew = {
        "#2E5E74": "#F08080",
        "#8CB2AB": "#F0A09F",
        "#F6F6D7": "#DEE0C2",
        "#6F9791": "#B7DF9C",
        "#DDE6DF": "#8CD6BA",
        "#3E5A6E": "#83A8C3",
      };
      // Find member types needing migration
      final toMigrate = memberTypesState.memberTypes.where((mt) {
        final hex = mt.color.toUpperCase();
        return oldToNew.keys.contains(hex);
      }).toList();
      if (toMigrate.isNotEmpty) {
        for (final mt in toMigrate) {
          final newHex = oldToNew[mt.color.toUpperCase()]!;
          final updated = member_types.MemberType(
            id: mt.id,
            name: mt.name,
            color: newHex,
            sessionType: mt.sessionType,
            isCardBased: mt.isCardBased,
            cardUsageFee: mt.cardUsageFee,
          );
          memberTypesNotifier.updateMemberType(updated);
        }
      }
      _migrationDone = true;
    }

    return Stack(
      children: [
        Column(
          children: [
            if (memberTypesState.isLoading) const LinearProgressIndicator(),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async => memberTypesNotifier.fetchMemberTypes(),
                child: ListView.builder(
                  padding: const EdgeInsets.only(bottom: 120),
                  itemCount: memberTypesState.memberTypes.length,
                  itemBuilder: (context, index) {
                    final type = memberTypesState.memberTypes[index];
                    Color color;
                    try {
                      final hex = type.color.replaceAll('#', '');
                      color = Color(int.parse('FF$hex', radix: 16));
                    } catch (_) {
                      color = kMemberTypeColors[0];
                    }
                    return Card(
                      color: AppDesignTokens.surface,
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: const BorderSide(color: AppDesignTokens.border),
                      ),
                      child: ListTile(
                        leading: CircleAvatar(backgroundColor: color),
                        title: Text(type.name, style: AppTypography.cardTitle),
                        subtitle: Text(
                          'Seans Türü: ${_sessionTypeLabel(type.sessionType)}',
                          style: AppTypography.caption,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              style: AppButtonStyles.compactIcon,
                              icon: const Icon(AppIcons.edit),
                              onPressed: () {
                                _showMemberTypeDialog(context, ref, type: type);
                              },
                            ),
                            IconButton(
                              color: AppDesignTokens.destructive,
                              icon: const Icon(AppIcons.delete),
                              onPressed: () async {
                                final confirmed = await showDialog<bool>(
                                  context: context,
                                  builder: (context) => AlertDialog(
                                    backgroundColor: AppDesignTokens.surface,
                                    title: const Text(
                                      'Sil',
                                      style: AppTypography.sectionTitle,
                                    ),
                                    content: const Text(
                                      'Silmek istediğinize emin misiniz?',
                                      style: AppTypography.body,
                                    ),
                                    actions: [
                                      OutlinedButton.icon(
                                        style: AppButtonStyles.secondary,
                                        onPressed: () =>
                                            Navigator.pop(context, false),
                                        icon: const Icon(
                                          AppIcons.close,
                                          size: 18,
                                        ),
                                        label: const Text('İptal'),
                                      ),
                                      ElevatedButton.icon(
                                        style: AppButtonStyles.destructive,
                                        onPressed: () =>
                                            Navigator.pop(context, true),
                                        icon: const Icon(
                                          AppIcons.delete,
                                          size: 18,
                                        ),
                                        label: const Text('Sil'),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed != true) return;
                                final token = await ref
                                    .read(
                                      member_types.memberTypesProvider.notifier,
                                    )
                                    .getToken();
                                if (token == null) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          actionFailureMessage(
                                            context,
                                            ActionFeedback.memberTypeDelete,
                                            'no auth token',
                                          ),
                                        ),
                                        backgroundColor: Colors.red,
                                      ),
                                    );
                                  }
                                  return;
                                }
                                await ref
                                    .read(
                                      member_types.memberTypesProvider.notifier,
                                    )
                                    .deleteMemberType(token, type.id);
                                final err = ref
                                    .read(member_types.memberTypesProvider)
                                    .error;
                                if (err == null) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          actionSuccessMessage(
                                            context,
                                            ActionFeedback.memberTypeDelete,
                                          ),
                                        ),
                                      ),
                                    );
                                  }
                                } else {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          actionFailureMessage(
                                            context,
                                            ActionFeedback.memberTypeDelete,
                                            err,
                                          ),
                                        ),
                                        backgroundColor: Colors.red,
                                      ),
                                    );
                                  }
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
        Positioned(
          bottom: 16,
          right: 16,
          child: GuidedTourTarget(
            id: GuidedTourTargets.settingsAdd('memberTypes'),
            child: FloatingActionButton(
              backgroundColor: AppDesignTokens.primaryAction,
              foregroundColor: AppDesignTokens.primaryActionForeground,
              key: const ValueKey('addMemberTypeFab'),
              onPressed: () => _showMemberTypeDialog(context, ref),
              child: const Icon(AppIcons.create),
              tooltip: 'Üye Tipi Ekle',
            ),
          ),
        ),
      ],
    );
  }

  // ...existing code...
}

void _showMemberTypeDialog(
  BuildContext context,
  WidgetRef ref, {
  member_types.MemberType? type,
}) {
  final formKey = GlobalKey<FormState>();
  final nameController = TextEditingController(text: type?.name ?? '');
  String selectedColor = (type != null && type.color.isNotEmpty)
      ? type.color
      : kMemberTypeColorHexes[0];
  final isEdit = type != null;
  String sessionType = type?.sessionType == 'individual'
      ? 'individual'
      : 'group';
  // Always initialize from type for edit, or defaults for create
  bool isCardBased = type?.isCardBased ?? false;
  final cardUsageFeeController = TextEditingController(
    text: (type != null)
        ? (type.cardUsageFee > 0 ? type.cardUsageFee.toString() : '')
        : '',
  );
  // Debug log initial dialog state
  // ignore: avoid_print
  print(
    '[MemberTypeDialog] isEdit=$isEdit isCardBased=$isCardBased cardUsageFee=${type?.cardUsageFee}',
  );

  showDialog(
    context: context,
    builder: (context) {
      return StatefulBuilder(
        builder: (context, setState) {
          return AlertDialog(
            backgroundColor: AppDesignTokens.surface,
            title: Text(
              isEdit ? 'Üye Tipini Düzenle' : 'Üye Tipi Ekle',
              style: AppTypography.sectionTitle,
            ),
            content: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      controller: nameController,
                      decoration: _settingsInputDecoration('Ad'),
                      validator: (v) =>
                          v == null || v.trim().isEmpty ? 'Ad girin' : null,
                    ),
                    const SizedBox(height: 16),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text('Renk', style: AppTypography.bodyStrong),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: List.generate(kMemberTypeColors.length, (i) {
                        final hex = kMemberTypeColorHexes[i];
                        final color = kMemberTypeColors[i];
                        return GestureDetector(
                          onTap: () {
                            selectedColor = hex;
                            setState(() {});
                          },
                          child: Container(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selectedColor == hex
                                    ? Colors.black
                                    : Colors.transparent,
                                width: 2,
                              ),
                            ),
                            child: CircleAvatar(
                              backgroundColor: color,
                              radius: 18,
                              child: selectedColor == hex
                                  ? const Icon(Icons.check, color: Colors.white)
                                  : null,
                            ),
                          ),
                        );
                      }),
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<String>(
                      initialValue: sessionType,
                      decoration: _settingsInputDecoration('Seans Türü'),
                      items: const [
                        DropdownMenuItem(value: 'group', child: Text('Grup')),
                        DropdownMenuItem(
                          value: 'individual',
                          child: Text('Bireysel'),
                        ),
                      ],
                      onChanged: (val) {
                        if (val == null) return;
                        setState(() {
                          sessionType = val;
                        });
                      },
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Kartlı Üyelik',
                            style: AppTypography.bodyStrong,
                          ),
                        ),
                        Switch(
                          value: isCardBased,
                          activeTrackColor: AppDesignTokens.selectedBackground,
                          activeThumbColor: AppDesignTokens.primaryAction,
                          onChanged: (val) {
                            setState(() {
                              isCardBased = val;
                              if (!isCardBased)
                                cardUsageFeeController.text = '';
                            });
                          },
                        ),
                      ],
                    ),
                    if (isCardBased) ...[
                      const SizedBox(height: 8),
                      TextFormField(
                        controller: cardUsageFeeController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: _settingsInputDecoration(
                          'Kart Basım Tutarı / Card Usage Fee',
                        ),
                        validator: (v) {
                          if (!isCardBased) return null;
                          if (v == null || v.trim().isEmpty)
                            return 'Gerekli / Required';
                          final fee = double.tryParse(v);
                          if (fee == null || fee < 0)
                            return 'Tutar 0 veya daha büyük olmalı / Fee must be >= 0';
                          return null;
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              OutlinedButton.icon(
                style: AppButtonStyles.secondary,
                onPressed: () => Navigator.pop(context),
                icon: const Icon(AppIcons.close, size: 18),
                label: const Text('İptal'),
              ),
              ElevatedButton.icon(
                style: AppButtonStyles.primary,
                onPressed: () async {
                  if (!formKey.currentState!.validate()) return;
                  final notifier = ref.read(
                    member_types.memberTypesProvider.notifier,
                  );
                  double fee = 0;
                  if (isCardBased) {
                    fee = double.tryParse(cardUsageFeeController.text) ?? 0;
                  }
                  final newType = member_types.MemberType(
                    id: isEdit ? type.id : '',
                    name: nameController.text.trim(),
                    color: selectedColor,
                    sessionType: sessionType,
                    isCardBased: isCardBased,
                    cardUsageFee: isCardBased ? fee : 0,
                  );
                  if (isEdit) {
                    await notifier.updateMemberType(newType);
                  } else {
                    await notifier.addMemberType(newType);
                  }
                  final err = ref.read(member_types.memberTypesProvider).error;
                  if (err == null) {
                    if (context.mounted) {
                      Navigator.pop(context);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            actionSuccessMessage(
                              context,
                              isEdit
                                  ? ActionFeedback.memberTypeUpdate
                                  : ActionFeedback.memberTypeCreate,
                            ),
                          ),
                        ),
                      );
                    }
                  } else {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            actionFailureMessage(
                              context,
                              isEdit
                                  ? ActionFeedback.memberTypeUpdate
                                  : ActionFeedback.memberTypeCreate,
                              err,
                            ),
                          ),
                          backgroundColor: Colors.red,
                        ),
                      );
                    }
                  }
                },
                icon: const Icon(AppIcons.save, size: 18),
                label: Text(isEdit ? 'Kaydet' : 'Ekle'),
              ),
            ],
          );
        },
      );
    },
  );
}

class _PaymentMethodsSection extends ConsumerWidget {
  const _PaymentMethodsSection();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final paymentMethodsState = ref.watch(
      payment_methods.paymentMethodsProvider,
    );
    final paymentMethodsNotifier = ref.read(
      payment_methods.paymentMethodsProvider.notifier,
    );

    return Stack(
      children: [
        Column(
          children: [
            if (paymentMethodsState.isLoading) const LinearProgressIndicator(),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async =>
                    paymentMethodsNotifier.fetchPaymentMethods(),
                child: ListView.builder(
                  padding: const EdgeInsets.only(bottom: 120),
                  itemCount: paymentMethodsState.paymentMethods.length,
                  itemBuilder: (context, index) {
                    final method = paymentMethodsState.paymentMethods[index];
                    return Card(
                      color: AppDesignTokens.surface,
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: const BorderSide(color: AppDesignTokens.border),
                      ),
                      child: ListTile(
                        title: Text(
                          method.name,
                          style: AppTypography.cardTitle,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              style: AppButtonStyles.compactIcon,
                              icon: const Icon(AppIcons.edit),
                              onPressed: () {
                                _showPaymentMethodDialog(
                                  context,
                                  ref,
                                  method: method,
                                );
                              },
                            ),
                            IconButton(
                              color: AppDesignTokens.destructive,
                              icon: const Icon(AppIcons.delete),
                              onPressed: () async {
                                final confirmed = await showDialog<bool>(
                                  context: context,
                                  builder: (context) => AlertDialog(
                                    backgroundColor: AppDesignTokens.surface,
                                    title: const Text(
                                      'Delete Payment Method',
                                      style: AppTypography.sectionTitle,
                                    ),
                                    content: const Text(
                                      'Are you sure you want to delete this payment method?',
                                      style: AppTypography.body,
                                    ),
                                    actions: [
                                      OutlinedButton.icon(
                                        style: AppButtonStyles.secondary,
                                        onPressed: () =>
                                            Navigator.pop(context, false),
                                        icon: const Icon(
                                          AppIcons.close,
                                          size: 18,
                                        ),
                                        label: const Text('Cancel'),
                                      ),
                                      ElevatedButton.icon(
                                        style: AppButtonStyles.destructive,
                                        onPressed: () =>
                                            Navigator.pop(context, true),
                                        icon: const Icon(
                                          AppIcons.delete,
                                          size: 18,
                                        ),
                                        label: const Text('Delete'),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed == true) {
                                  final token = await ref
                                      .read(
                                        payment_methods
                                            .paymentMethodsProvider
                                            .notifier,
                                      )
                                      .getToken();
                                  if (token == null) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            actionFailureMessage(
                                              context,
                                              ActionFeedback
                                                  .paymentMethodDelete,
                                              'no auth token',
                                            ),
                                          ),
                                          backgroundColor: Colors.red,
                                        ),
                                      );
                                    }
                                    return;
                                  }
                                  await ref
                                      .read(
                                        payment_methods
                                            .paymentMethodsProvider
                                            .notifier,
                                      )
                                      .deletePaymentMethod(token, method.id);
                                  final err = ref
                                      .read(
                                        payment_methods.paymentMethodsProvider,
                                      )
                                      .error;
                                  if (err == null) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            actionSuccessMessage(
                                              context,
                                              ActionFeedback
                                                  .paymentMethodDelete,
                                            ),
                                          ),
                                        ),
                                      );
                                    }
                                  } else {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            actionFailureMessage(
                                              context,
                                              ActionFeedback
                                                  .paymentMethodDelete,
                                              err,
                                            ),
                                          ),
                                          backgroundColor: Colors.red,
                                        ),
                                      );
                                    }
                                  }
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
        Positioned(
          bottom: 16,
          right: 16,
          child: GuidedTourTarget(
            id: GuidedTourTargets.settingsAdd('paymentMethods'),
            child: FloatingActionButton(
              backgroundColor: AppDesignTokens.primaryAction,
              foregroundColor: AppDesignTokens.primaryActionForeground,
              key: const ValueKey('addPaymentMethodFab'),
              onPressed: () => _showPaymentMethodDialog(context, ref),
              child: const Icon(AppIcons.create),
              tooltip: 'Ödeme Yöntemi Ekle',
            ),
          ),
        ),
      ],
    );
  }
}

void _showPaymentMethodDialog(
  BuildContext context,
  WidgetRef ref, {
  payment_methods.PaymentMethod? method,
}) {
  final formKey = GlobalKey<FormState>();
  final nameController = TextEditingController(text: method?.name ?? '');
  final isEdit = method != null;

  showDialog(
    context: context,
    builder: (context) {
      return AlertDialog(
        backgroundColor: AppDesignTokens.surface,
        title: Text(
          isEdit ? 'Ödeme Yöntemini Düzenle' : 'Ödeme Yöntemi Ekle',
          style: AppTypography.sectionTitle,
        ),
        content: Form(
          key: formKey,
          child: TextFormField(
            controller: nameController,
            decoration: _settingsInputDecoration('Ad'),
            validator: (v) =>
                v == null || v.trim().isEmpty ? 'Enter name' : null,
          ),
        ),
        actions: [
          OutlinedButton.icon(
            style: AppButtonStyles.secondary,
            onPressed: () => Navigator.pop(context),
            icon: const Icon(AppIcons.close, size: 18),
            label: const Text('İptal'),
          ),
          ElevatedButton.icon(
            style: AppButtonStyles.primary,
            onPressed: () async {
              if (!formKey.currentState!.validate()) return;
              final notifier = ref.read(
                payment_methods.paymentMethodsProvider.notifier,
              );
              final newMethod = payment_methods.PaymentMethod(
                id: isEdit ? method.id : '',
                name: nameController.text.trim(),
              );
              if (isEdit) {
                await notifier.updatePaymentMethod(newMethod);
              } else {
                await notifier.addPaymentMethod(newMethod);
              }
              final err = ref
                  .read(payment_methods.paymentMethodsProvider)
                  .error;
              if (err == null) {
                if (context.mounted) {
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        actionSuccessMessage(
                          context,
                          isEdit
                              ? ActionFeedback.paymentMethodUpdate
                              : ActionFeedback.paymentMethodCreate,
                        ),
                      ),
                    ),
                  );
                }
              } else {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        actionFailureMessage(
                          context,
                          isEdit
                              ? ActionFeedback.paymentMethodUpdate
                              : ActionFeedback.paymentMethodCreate,
                          err,
                        ),
                      ),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              }
            },
            icon: const Icon(AppIcons.save, size: 18),
            label: Text(isEdit ? 'Kaydet' : 'Ekle'),
          ),
        ],
      );
    },
  );
}

class _SalonsSection extends ConsumerWidget {
  const _SalonsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final salonsState = ref.watch(salonsProvider);
    final salonsNotifier = ref.read(salonsProvider.notifier);

    return Stack(
      children: [
        Column(
          children: [
            if (salonsState.isLoading) const LinearProgressIndicator(),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async => salonsNotifier.fetchSalons(),
                child: ListView.builder(
                  padding: const EdgeInsets.only(bottom: 120),
                  itemCount: salonsState.salons.length,
                  itemBuilder: (context, index) {
                    final salon = salonsState.salons[index];
                    return Card(
                      color: AppDesignTokens.surface,
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: const BorderSide(color: AppDesignTokens.border),
                      ),
                      child: ListTile(
                        title: Text(salon.name, style: AppTypography.cardTitle),
                        subtitle: Text(
                          salon.type,
                          style: AppTypography.caption,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              style: AppButtonStyles.compactIcon,
                              icon: const Icon(AppIcons.edit),
                              onPressed: () {
                                _showSalonDialog(context, ref, salon: salon);
                              },
                            ),
                            IconButton(
                              color: AppDesignTokens.destructive,
                              icon: const Icon(AppIcons.delete),
                              onPressed: () async {
                                final confirmed = await showDialog<bool>(
                                  context: context,
                                  builder: (context) => AlertDialog(
                                    backgroundColor: AppDesignTokens.surface,
                                    title: const Text(
                                      'Delete Salon',
                                      style: AppTypography.sectionTitle,
                                    ),
                                    content: const Text(
                                      'Are you sure you want to delete this salon?',
                                      style: AppTypography.body,
                                    ),
                                    actions: [
                                      OutlinedButton.icon(
                                        style: AppButtonStyles.secondary,
                                        onPressed: () =>
                                            Navigator.pop(context, false),
                                        icon: const Icon(
                                          AppIcons.close,
                                          size: 18,
                                        ),
                                        label: const Text('Cancel'),
                                      ),
                                      ElevatedButton.icon(
                                        style: AppButtonStyles.destructive,
                                        onPressed: () =>
                                            Navigator.pop(context, true),
                                        icon: const Icon(
                                          AppIcons.delete,
                                          size: 18,
                                        ),
                                        label: const Text('Delete'),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed == true) {
                                  final token = await ref
                                      .read(salonsProvider.notifier)
                                      .getToken();
                                  if (token == null) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            actionFailureMessage(
                                              context,
                                              ActionFeedback.salonDelete,
                                              'no auth token',
                                            ),
                                          ),
                                          backgroundColor: Colors.red,
                                        ),
                                      );
                                    }
                                    return;
                                  }
                                  await ref
                                      .read(salonsProvider.notifier)
                                      .deleteSalon(token, salon.id);
                                  final err = ref.read(salonsProvider).error;
                                  if (err == null) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            actionSuccessMessage(
                                              context,
                                              ActionFeedback.salonDelete,
                                            ),
                                          ),
                                        ),
                                      );
                                    }
                                  } else {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            actionFailureMessage(
                                              context,
                                              ActionFeedback.salonDelete,
                                              err,
                                            ),
                                          ),
                                          backgroundColor: Colors.red,
                                        ),
                                      );
                                    }
                                  }
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
        Positioned(
          bottom: 16,
          right: 16,
          child: GuidedTourTarget(
            id: GuidedTourTargets.settingsAdd('salons'),
            child: FloatingActionButton(
              backgroundColor: AppDesignTokens.primaryAction,
              foregroundColor: AppDesignTokens.primaryActionForeground,
              key: const ValueKey('addSalonFab'),
              onPressed: () => _showSalonDialog(context, ref),
              child: const Icon(AppIcons.create),
              tooltip: 'Salon Ekle',
            ),
          ),
        ),
      ],
    );
  }
}

void _showSalonDialog(BuildContext context, WidgetRef ref, {Salon? salon}) {
  final formKey = GlobalKey<FormState>();
  final nameController = TextEditingController(text: salon?.name ?? '');
  String type = salon?.type ?? '';
  final isEdit = salon != null;

  showDialog(
    context: context,
    builder: (context) {
      return AlertDialog(
        backgroundColor: AppDesignTokens.surface,
        title: Text(
          isEdit ? 'Salonu Düzenle' : 'Salon Ekle',
          style: AppTypography.sectionTitle,
        ),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: nameController,
                decoration: _settingsInputDecoration('Ad'),
                validator: (v) =>
                    v == null || v.trim().isEmpty ? 'Enter name' : null,
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                value: type.isNotEmpty ? type : null,
                decoration: _settingsInputDecoration('Salon Tipi'),
                items: const [
                  DropdownMenuItem(value: 'Yoga', child: Text('Yoga')),
                  DropdownMenuItem(value: 'Pilates', child: Text('Pilates')),
                ],
                validator: (v) =>
                    v == null || v.isEmpty ? 'Select salon type' : null,
                onChanged: (v) => type = v ?? '',
              ),
            ],
          ),
        ),
        actions: [
          OutlinedButton.icon(
            style: AppButtonStyles.secondary,
            onPressed: () => Navigator.pop(context),
            icon: const Icon(AppIcons.close, size: 18),
            label: const Text('İptal'),
          ),
          ElevatedButton.icon(
            style: AppButtonStyles.primary,
            onPressed: () async {
              if (!formKey.currentState!.validate()) return;
              final salonsNotifier = ref.read(salonsProvider.notifier);
              final newSalon = Salon(
                id: isEdit ? salon.id : 0,
                name: nameController.text.trim(),
                type: type,
              );
              if (isEdit) {
                await salonsNotifier.updateSalon(newSalon);
              } else {
                await salonsNotifier.addSalon(newSalon);
              }
              final err = ref.read(salonsProvider).error;
              if (err == null) {
                if (context.mounted) {
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        actionSuccessMessage(
                          context,
                          isEdit
                              ? ActionFeedback.salonUpdate
                              : ActionFeedback.salonCreate,
                        ),
                      ),
                    ),
                  );
                }
              } else {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        actionFailureMessage(
                          context,
                          isEdit
                              ? ActionFeedback.salonUpdate
                              : ActionFeedback.salonCreate,
                          err,
                        ),
                      ),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              }
            },
            icon: const Icon(AppIcons.save, size: 18),
            label: Text(isEdit ? 'Kaydet' : 'Ekle'),
          ),
        ],
      );
    },
  );
}

class _EquipmentSection extends ConsumerWidget {
  const _EquipmentSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final equipmentState = ref.watch(equipmentProvider);
    final equipmentNotifier = ref.read(equipmentProvider.notifier);
    final salonsState = ref.watch(salonsProvider);

    return Stack(
      children: [
        Column(
          children: [
            if (equipmentState.isLoading) const LinearProgressIndicator(),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async => equipmentNotifier.fetchEquipment(),
                child: ListView.builder(
                  padding: const EdgeInsets.only(bottom: 120),
                  itemCount: equipmentState.equipmentList.length,
                  itemBuilder: (context, index) {
                    final equipment = equipmentState.equipmentList[index];
                    final salon = salonsState.salons.firstWhere(
                      (s) => s.id == equipment.salonId,
                      orElse: () => Salon(id: 0, name: 'Unknown', type: ''),
                    );
                    return Card(
                      color: AppDesignTokens.surface,
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: const BorderSide(color: AppDesignTokens.border),
                      ),
                      child: ListTile(
                        title: Text(
                          equipment.name,
                          style: AppTypography.cardTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${equipment.type} • ${salon.name}',
                          style: AppTypography.caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              style: AppButtonStyles.compactIcon,
                              icon: const Icon(AppIcons.edit),
                              onPressed: () {
                                _showEquipmentDialog(
                                  context,
                                  ref,
                                  salonsState.salons,
                                  equipment: equipment,
                                );
                              },
                            ),
                            IconButton(
                              color: AppDesignTokens.destructive,
                              icon: const Icon(AppIcons.delete),
                              onPressed: () async {
                                final confirmed = await showDialog<bool>(
                                  context: context,
                                  builder: (context) => AlertDialog(
                                    backgroundColor: AppDesignTokens.surface,
                                    title: const Text(
                                      'Delete Equipment',
                                      style: AppTypography.sectionTitle,
                                    ),
                                    content: const Text(
                                      'Are you sure you want to delete this equipment?',
                                      style: AppTypography.body,
                                    ),
                                    actions: [
                                      OutlinedButton.icon(
                                        style: AppButtonStyles.secondary,
                                        onPressed: () =>
                                            Navigator.pop(context, false),
                                        icon: const Icon(
                                          AppIcons.close,
                                          size: 18,
                                        ),
                                        label: const Text('Cancel'),
                                      ),
                                      ElevatedButton.icon(
                                        style: AppButtonStyles.destructive,
                                        onPressed: () =>
                                            Navigator.pop(context, true),
                                        icon: const Icon(
                                          AppIcons.delete,
                                          size: 18,
                                        ),
                                        label: const Text('Delete'),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed == true) {
                                  final token = await ref
                                      .read(equipmentProvider.notifier)
                                      .getToken();
                                  if (token == null) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            actionFailureMessage(
                                              context,
                                              ActionFeedback.equipmentDelete,
                                              'no auth token',
                                            ),
                                          ),
                                          backgroundColor: Colors.red,
                                        ),
                                      );
                                    }
                                    return;
                                  }
                                  await ref
                                      .read(equipmentProvider.notifier)
                                      .deleteEquipment(token, equipment.id);
                                  final err = ref.read(equipmentProvider).error;
                                  if (err == null) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            actionSuccessMessage(
                                              context,
                                              ActionFeedback.equipmentDelete,
                                            ),
                                          ),
                                        ),
                                      );
                                    }
                                  } else {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            actionFailureMessage(
                                              context,
                                              ActionFeedback.equipmentDelete,
                                              err,
                                            ),
                                          ),
                                          backgroundColor: Colors.red,
                                        ),
                                      );
                                    }
                                  }
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
        Positioned(
          bottom: 16,
          right: 16,
          child: GuidedTourTarget(
            id: GuidedTourTargets.settingsAdd('equipment'),
            child: FloatingActionButton(
              backgroundColor: AppDesignTokens.primaryAction,
              foregroundColor: AppDesignTokens.primaryActionForeground,
              key: const ValueKey('addEquipmentFab'),
              onPressed: () =>
                  _showEquipmentDialog(context, ref, salonsState.salons),
              child: const Icon(AppIcons.create),
              tooltip: 'Ekipman Ekle',
            ),
          ),
        ),
      ],
    );
  }
}

void _showEquipmentDialog(
  BuildContext context,
  WidgetRef ref,
  List<Salon> salons, {
  Equipment? equipment,
}) {
  final formKey = GlobalKey<FormState>();
  final nameController = TextEditingController(text: equipment?.name ?? '');
  String type = equipment?.type ?? '';
  int? selectedSalonId = equipment?.salonId;
  final isEdit = equipment != null;

  showDialog(
    context: context,
    builder: (context) {
      return AlertDialog(
        backgroundColor: AppDesignTokens.surface,
        title: Text(
          isEdit ? 'Ekipmanı Düzenle' : 'Ekipman Ekle',
          style: AppTypography.sectionTitle,
        ),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: nameController,
                decoration: _settingsInputDecoration('Ad'),
                validator: (v) =>
                    v == null || v.trim().isEmpty ? 'Enter name' : null,
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                value: type.isNotEmpty ? type : null,
                decoration: _settingsInputDecoration('Ekipman Tipi'),
                items: const [
                  DropdownMenuItem(value: 'Mat', child: Text('Mat')),
                  DropdownMenuItem(value: 'Reformer', child: Text('Reformer')),
                ],
                validator: (v) =>
                    v == null || v.isEmpty ? 'Select equipment type' : null,
                onChanged: (v) => type = v ?? '',
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<int>(
                value: selectedSalonId,
                decoration: _settingsInputDecoration('Salon'),
                items: salons
                    .map(
                      (salon) => DropdownMenuItem(
                        value: salon.id,
                        child: Text('${salon.name} (${salon.type})'),
                      ),
                    )
                    .toList(),
                validator: (v) => v == null ? 'Select salon' : null,
                onChanged: (v) => selectedSalonId = v,
              ),
            ],
          ),
        ),
        actions: [
          OutlinedButton.icon(
            style: AppButtonStyles.secondary,
            onPressed: () => Navigator.pop(context),
            icon: const Icon(AppIcons.close, size: 18),
            label: const Text('İptal'),
          ),
          ElevatedButton.icon(
            style: AppButtonStyles.primary,
            onPressed: () async {
              if (!formKey.currentState!.validate()) return;
              // Business rules: Yoga salons must use Mat, Pilates salons must use Reformer
              final selectedSalon = salons.firstWhere(
                (s) => s.id == selectedSalonId,
                orElse: () => Salon(id: 0, name: '', type: ''),
              );
              if ((selectedSalon.type == 'Yoga' && type != 'Mat') ||
                  (selectedSalon.type == 'Pilates' && type != 'Reformer')) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        'Invalid combination: $type can only be assigned to ${selectedSalon.type} salons.',
                      ),
                    ),
                  );
                }
                return;
              }
              final equipmentNotifier = ref.read(equipmentProvider.notifier);
              final newEquipment = Equipment(
                id: isEdit ? equipment.id : 0,
                name: nameController.text.trim(),
                type: type,
                salonId: selectedSalonId!,
              );
              if (isEdit) {
                await equipmentNotifier.updateEquipment(newEquipment, []);
              } else {
                await equipmentNotifier.addEquipment(newEquipment);
              }
              final err = ref.read(equipmentProvider).error;
              if (err == null) {
                if (context.mounted) {
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        actionSuccessMessage(
                          context,
                          isEdit
                              ? ActionFeedback.equipmentUpdate
                              : ActionFeedback.equipmentCreate,
                        ),
                      ),
                    ),
                  );
                }
              } else {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        actionFailureMessage(
                          context,
                          isEdit
                              ? ActionFeedback.equipmentUpdate
                              : ActionFeedback.equipmentCreate,
                          err,
                        ),
                      ),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              }
            },
            icon: const Icon(AppIcons.save, size: 18),
            label: Text(isEdit ? 'Kaydet' : 'Ekle'),
          ),
        ],
      );
    },
  );
}
