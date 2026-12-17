import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/reports_provider.dart';
import '../providers/auth_provider.dart';
import '../providers/main_navigation_provider.dart';
import '../providers/member_provider.dart';
import '../providers/salons_provider.dart';
import '../l10n/app_localizations.dart';
import '../utils/currency_formatter.dart';
import '../utils/action_feedback.dart';
import '../widgets/manual_card_usage_dialog.dart';
import '../widgets/notification_bell_button.dart';
import 'manual_card_usage_history_page.dart';
import '../theme/app_design_tokens.dart';

/// Resolves the effective report range: quick ranges are re-anchored to
/// [now] on every refresh (so "today" survives midnight), while a custom
/// picker range ([quickRange] == null) is preserved as selected.
DateTimeRange? resolveReportDateRange({
  required String? quickRange,
  required DateTimeRange? customRange,
  required DateTime now,
}) {
  if (quickRange != null) {
    return _ReportsPageState._rangeForQuickRange(quickRange, now);
  }
  return customRange;
}

class ReportsPage extends ConsumerStatefulWidget {
  /// Active-tab key published by MainPage; the page only fetches while shown.
  static const String navKey = 'reports';

  /// Injectable clock for quick-range anchoring (tests).
  final DateTime Function() clock;

  const ReportsPage({super.key, this.clock = DateTime.now});

  @override
  ConsumerState<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends ConsumerState<ReportsPage>
    with WidgetsBindingObserver {
  static const String _cardActionAdd = 'add';
  static const String _cardActionHistory = 'history';

  // Color parser for member type dots
  Color _parseColor(dynamic colorValue) {
    if (colorValue is Color) return colorValue;
    if (colorValue is int) return Color(colorValue);
    if (colorValue is String) {
      try {
        final hex = colorValue.replaceAll('#', '');
        if (hex.length == 6) {
          return Color(int.parse('FF$hex', radix: 16));
        } else if (hex.length == 8) {
          return Color(int.parse(hex, radix: 16));
        }
      } catch (_) {}
    }
    return AppDesignTokens.backgroundSecondary;
  }

  DateTimeRange? _dateRange;
  // Backend `mode` contract value, derived from the selected quick range.
  String _rangeType = 'monthly';
  String? _quickRange = 'thisMonth';
  int? _selectedSalonId;
  int _activeMemberCount = 0;
  int _passiveMemberCount = 0;

  static const List<String> _quickRangeKeys = [
    'today',
    'yesterday',
    'thisWeek',
    'thisMonth',
    'lastMonth',
    'thisYear',
    'last3Months',
    'last6Months',
    'last1Year',
  ];

  static const Map<String, String> _quickRangeFallbackLabels = {
    'today': 'Bugün',
    'yesterday': 'Dün',
    'thisWeek': 'Bu hafta',
    'thisMonth': 'Bu ay',
    'lastMonth': 'Geçen ay',
    'thisYear': 'Bu yıl',
    'last3Months': 'Son 3 ay',
    'last6Months': 'Son 6 ay',
    'last1Year': 'Son 1 yıl',
  };

  static String _apiModeForQuickRange(String key) {
    switch (key) {
      case 'today':
      case 'yesterday':
        return 'daily';
      case 'thisWeek':
        return 'weekly';
      default:
        return 'monthly';
    }
  }

  static DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  /// Calendar-month subtraction, clamped to the last valid day of the target month.
  static DateTime _minusMonths(DateTime date, int months) {
    final totalMonths = date.year * 12 + (date.month - 1) - months;
    final year = totalMonths ~/ 12;
    final month = totalMonths % 12 + 1;
    final lastDayOfMonth = DateTime(year, month + 1, 0).day;
    return DateTime(
      year,
      month,
      date.day <= lastDayOfMonth ? date.day : lastDayOfMonth,
    );
  }

  static DateTimeRange _rangeForQuickRange(String key, DateTime now) {
    final today = _dateOnly(now);
    switch (key) {
      case 'today':
        return DateTimeRange(start: today, end: today);
      case 'yesterday':
        final yesterday = DateTime(today.year, today.month, today.day - 1);
        return DateTimeRange(start: yesterday, end: yesterday);
      case 'thisWeek':
        final monday = DateTime(
          today.year,
          today.month,
          today.day - (today.weekday - 1),
        );
        return DateTimeRange(start: monday, end: today);
      case 'lastMonth':
        return DateTimeRange(
          start: DateTime(today.year, today.month - 1, 1),
          end: DateTime(today.year, today.month, 0),
        );
      case 'thisYear':
        return DateTimeRange(start: DateTime(today.year, 1, 1), end: today);
      case 'last3Months':
        return DateTimeRange(start: _minusMonths(today, 3), end: today);
      case 'last6Months':
        return DateTimeRange(start: _minusMonths(today, 6), end: today);
      case 'last1Year':
        return DateTimeRange(start: _minusMonths(today, 12), end: today);
      case 'thisMonth':
      default:
        return DateTimeRange(
          start: DateTime(today.year, today.month, 1),
          end: today,
        );
    }
  }

  /// True once report inputs changed (or never loaded) and a fetch is owed
  /// the next time the page is visible.
  bool _stale = true;
  int _inFlight = 0;
  // Set when an invalidation arrives mid-request so the mutation is never
  // lost: exactly one follow-up fetch runs after in-flight requests settle.
  bool _refreshQueued = false;
  int _memberCountSeq = 0;

  bool get _isVisible => ref.read(activeMainTabProvider) == ReportsPage.navKey;

  /// Invalidation path: refresh now if visible (coalescing with any
  /// in-flight request), otherwise owe a refresh for the next visit.
  void _refreshIfVisible() {
    _stale = true;
    if (!_isVisible) return;
    if (_inFlight > 0) {
      _refreshQueued = true;
      return;
    }
    _refreshReports();
  }

  /// Direct path (first visit, filters, pull-to-refresh). Always issues a
  /// request; superseded responses are discarded by ReportsNotifier.
  Future<void> _refreshReports() async {
    final auth = ref.read(authProvider);
    final token = auth.token;
    if (token == null) return;
    final session = auth.sessionGeneration;
    // Quick ranges re-anchor to "now" so a page left open across midnight
    // doesn't keep querying yesterday; custom ranges stay as picked.
    final range = resolveReportDateRange(
      quickRange: _quickRange,
      customRange: _dateRange,
      now: widget.clock(),
    );
    if (range == null) return;
    if (_dateRange != range) {
      _dateRange = range;
      if (mounted) setState(() {});
    }
    _stale = false;
    _inFlight++;
    try {
      await Future.wait([
        ref
            .read(reportsProvider.notifier)
            .fetchReports(
              token: token,
              rangeType: _rangeType,
              startDate: range.start,
              endDate: range.end,
              salonId: _selectedSalonId,
            ),
        _refreshMemberCounts(),
      ]);
    } finally {
      _inFlight--;
    }
    if (!mounted || _inFlight > 0) return;
    if (ref.read(authProvider).sessionGeneration != session) return;
    if (_refreshQueued) {
      _refreshQueued = false;
      await _refreshReports();
    }
  }

  Future<void> _refreshMemberCounts() async {
    final auth = ref.read(authProvider);
    final token = auth.token;
    if (token == null) return;
    final seq = ++_memberCountSeq;
    final session = auth.sessionGeneration;
    await ref.read(memberProvider.notifier).fetchAllMembers(token);
    // Discard if disposed, superseded by a newer count request, or the
    // session changed while awaiting.
    if (!mounted ||
        seq != _memberCountSeq ||
        ref.read(authProvider).sessionGeneration != session) {
      return;
    }
    final members = ref.read(memberProvider).members;
    setState(() {
      _activeMemberCount = members.where((member) => member.isActive).length;
      _passiveMemberCount = members.where((member) => !member.isActive).length;
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _rangeType = _apiModeForQuickRange(_quickRange!);
    _dateRange = _rangeForQuickRange(_quickRange!, widget.clock());
    // Lazy: the first fetch happens when the tab first becomes visible (see
    // the activeMainTabProvider listener in build), not at app start.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_isVisible && _stale) _refreshReports();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Returning to the app may cross a day boundary or follow changes made
    // elsewhere; refresh once if visible, else on next visit.
    if (state == AppLifecycleState.resumed) {
      _refreshIfVisible();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(reportsInvalidationProvider, (_, _) {
      _refreshIfVisible();
    });
    ref.listen<String?>(activeMainTabProvider, (previous, next) {
      if (next == ReportsPage.navKey && previous != next && _stale) {
        _refreshReports();
      }
    });
    final loc = AppLocalizations.of(context);
    final auth = ref.watch(authProvider);
    final isAdmin = auth.role == 'admin';
    final assignedSalonIds = auth.assignedSalonIds;
    final salonsState = ref.watch(salonsProvider);
    final salons = salonsState.salons;
    final reportsState = ref.watch(reportsProvider);

    // Instructor can only see their assigned salons
    final availableSalons = isAdmin
        ? salons
        : salons.where((s) => assignedSalonIds.contains(s.id)).toList();

    return Scaffold(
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
            loc?.translate('reports') ?? 'Reports',
            style: AppTypography.sectionTitle,
            textAlign: TextAlign.left,
          ),
        ),
        elevation: 0,
        actions: [
          NotificationBellButton(token: auth.token ?? ''),
          const Padding(padding: EdgeInsets.only(right: 8)),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildFilters(context, availableSalons, isAdmin, loc),
            const SizedBox(height: 16),
            if (reportsState.loading)
              const Center(child: CircularProgressIndicator()),
            if (reportsState.error != null)
              Center(
                child: Text(
                  reportsState.error!,
                  style: AppTypography.body.copyWith(
                    color: AppDesignTokens.error,
                  ),
                ),
              ),
            if (!reportsState.loading && reportsState.error == null)
              Expanded(child: _buildReportContent(reportsState.data, loc)),
          ],
        ),
      ),
    );
  }

  Widget _buildFilters(
    BuildContext context,
    List salons,
    bool isAdmin,
    AppLocalizations? loc,
  ) {
    return Wrap(
      spacing: 16,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // Date Range Picker
        OutlinedButton.icon(
          icon: const Icon(
            Icons.date_range,
            color: AppDesignTokens.textPrimary,
          ),
          label: Text(
            _dateRange == null
                ? (loc?.translate('selectDateRange') ?? 'Select Date Range')
                : '${_dateRange!.start.year}/${_dateRange!.start.month}/${_dateRange!.start.day} - '
                      '${_dateRange!.end.year}/${_dateRange!.end.month}/${_dateRange!.end.day}',
            style: AppTypography.label,
          ),
          style: AppButtonStyles.toolbar,
          onPressed: () async {
            final picked = await showDateRangePicker(
              context: context,
              firstDate: DateTime(2022, 1, 1),
              lastDate: DateTime.now().add(const Duration(days: 365)),
              initialDateRange: _dateRange,
              builder: (context, child) {
                return Theme(
                  data: Theme.of(context).copyWith(
                    colorScheme: const ColorScheme.light(
                      primary: AppDesignTokens.primaryAction,
                      onPrimary: AppDesignTokens.primaryActionForeground,
                      surface: AppDesignTokens.surface,
                      onSurface: AppDesignTokens.textPrimary,
                    ),
                    datePickerTheme: DatePickerThemeData(
                      backgroundColor: AppDesignTokens.surface,
                      surfaceTintColor: AppDesignTokens.surface,
                      headerBackgroundColor: AppDesignTokens.primaryAction,
                      headerForegroundColor:
                          AppDesignTokens.primaryActionForeground,
                      rangePickerBackgroundColor: AppDesignTokens.surface,
                      rangePickerSurfaceTintColor: AppDesignTokens.surface,
                      rangePickerHeaderBackgroundColor: AppDesignTokens.surface,
                      rangePickerHeaderForegroundColor:
                          AppDesignTokens.textPrimary,
                      rangePickerHeaderHeadlineStyle:
                          AppTypography.sectionTitle,
                      rangePickerHeaderHelpStyle: AppTypography.label,
                      weekdayStyle: AppTypography.label,
                      dayStyle: AppTypography.body,
                      yearStyle: AppTypography.body,
                      dividerColor: AppDesignTokens.divider,
                      rangeSelectionBackgroundColor:
                          AppDesignTokens.selectedBackground,
                      dayBackgroundColor: WidgetStateProperty.resolveWith((
                        states,
                      ) {
                        if (states.contains(WidgetState.selected)) {
                          return AppDesignTokens.primaryAction;
                        }
                        return Colors.transparent;
                      }),
                      dayForegroundColor: WidgetStateProperty.resolveWith((
                        states,
                      ) {
                        if (states.contains(WidgetState.selected)) {
                          return AppDesignTokens.primaryActionForeground;
                        }
                        if (states.contains(WidgetState.disabled)) {
                          return AppDesignTokens.disabledForeground;
                        }
                        return AppDesignTokens.textPrimary;
                      }),
                      todayForegroundColor: const WidgetStatePropertyAll(
                        AppDesignTokens.textPrimary,
                      ),
                      todayBorder: const BorderSide(
                        color: AppDesignTokens.textPrimary,
                      ),
                      cancelButtonStyle: AppButtonStyles.secondary,
                      confirmButtonStyle: AppButtonStyles.primary,
                    ),
                  ),
                  child: child!,
                );
              },
            );
            if (picked != null) {
              setState(() {
                _dateRange = picked;
                _quickRange = null;
              });
              _refreshReports();
            }
          },
        ),
        // Quick Range Dropdown
        DropdownButton<String>(
          value: _quickRange,
          hint: Text(loc?.translate('customRange') ?? 'Özel Aralık'),
          items: _quickRangeKeys
              .map(
                (key) => DropdownMenuItem(
                  value: key,
                  child: Text(
                    loc?.translate(key) ?? _quickRangeFallbackLabels[key]!,
                  ),
                ),
              )
              .toList(),
          onChanged: (val) {
            if (val == null) return;
            setState(() {
              _quickRange = val;
              _rangeType = _apiModeForQuickRange(val);
              _dateRange = _rangeForQuickRange(val, widget.clock());
            });
            _refreshReports();
          },
        ),
        // Salon Filter
        DropdownButton<int?>(
          value: _selectedSalonId,
          hint: Text(loc?.translate('salon') ?? 'Salon'),
          items: [
            DropdownMenuItem<int?>(
              value: null,
              child: Text(loc?.translate('allSalons') ?? 'All Salons'),
            ),
            ...salons.map<DropdownMenuItem<int?>>(
              (s) => DropdownMenuItem(value: s.id, child: Text(s.name)),
            ),
          ],
          onChanged: (val) {
            setState(() => _selectedSalonId = val);
            _refreshReports();
          },
        ),
        // Instructor Filter (admin only, placeholder for now)
        if (isAdmin)
          const SizedBox(width: 0), // TODO: Add instructor filter if needed
        // Refresh Button
        IconButton(
          icon: const Icon(Icons.refresh, color: AppDesignTokens.textPrimary),
          style: AppButtonStyles.compactIcon,
          tooltip: loc?.translate('edit') ?? 'Refresh',
          onPressed: () {
            _refreshReports();
          },
        ),
      ],
    );
  }

  Widget _buildReportContent(Map<String, dynamic> data, AppLocalizations? loc) {
    if (data.isEmpty) {
      return RefreshIndicator(
        onRefresh: _refreshReports,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(top: 120),
          children: [
            Center(
              child: Text(
                loc?.translate('noData') ??
                    'No report data for selected filters.',
              ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isMobile = constraints.maxWidth < 600;
        return RefreshIndicator(
          onRefresh: _refreshReports,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 120),
            children: [
              _buildSummaryCardsV2(data, loc, isMobile),
              const SizedBox(height: 16),
              _buildCardBasedMembershipSection(data),
              const SizedBox(height: 16),
              _buildMemberTypeBreakdown(data, loc),
              const SizedBox(height: 16),
              _buildInstructorSessionSection(data),
              const SizedBox(height: 16),
              _buildOccupancyBreakdown(data, loc),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSummaryCardsV2(
    Map<String, dynamic> data,
    AppLocalizations? loc,
    bool isMobile,
  ) {
    final summary = (data['summary'] as Map<String, dynamic>?) ?? {};
    final generalCards = [
      _SummaryCard(
        title: 'Aktif Üye',
        value: _activeMemberCount.toString(),
        icon: Icons.person,
      ),
      _SummaryCard(
        title: 'Pasif Üye',
        value: _passiveMemberCount.toString(),
        icon: Icons.person_off,
      ),
    ];

    final incomeCards = [
      _SummaryCard(
        title: 'Satılan Paket Tutarı',
        value: summary['soldPackageRevenue'] != null
            ? formatCurrency(summary['soldPackageRevenue'])
            : '-',
        icon: Icons.card_giftcard,
      ),
      _SummaryCard(
        title: 'Kartlı Sistem Geliri',
        value: summary['cardBasedRevenue'] != null
            ? formatCurrency(summary['cardBasedRevenue'])
            : '-',
        icon: Icons.credit_card,
      ),
      _SummaryCard(
        title: 'Toplam Gelir',
        value: summary['totalIncome'] != null
            ? formatCurrency(summary['totalIncome'])
            : '-',
        icon: Icons.trending_up,
      ),
    ];

    final paymentCards = [
      _SummaryCard(
        title: 'Alınan Ödemeler',
        value: summary['receivedPayments'] != null
            ? formatCurrency(summary['receivedPayments'])
            : '-',
        icon: Icons.check_circle,
      ),
      _SummaryCard(
        title: 'Bekleyen Ödemeler',
        value: summary['pendingPayments'] != null
            ? formatCurrency(summary['pendingPayments'])
            : '-',
        icon: Icons.hourglass_empty,
      ),
    ];

    final expenseCards = [
      _SummaryCard(
        title: 'Toplam Gider',
        value: summary['totalExpenses'] != null
            ? formatCurrency(summary['totalExpenses'])
            : '-',
        icon: Icons.money_off,
      ),
      _SummaryCard(
        title:
            loc?.translate('estimatedInstructorCost') ??
            'Tahmini Eğitmen Gideri',
        value: formatCurrency(
          _toDouble(summary['estimatedInstructorCost']) ?? 0,
        ),
        icon: Icons.school,
      ),
    ];

    final netProfit = _toDouble(summary['netProfit']);
    final netProfitValue = netProfit != null
        ? formatCurrency(netProfit)
        : (summary['netProfit'] != null
              ? formatCurrency(summary['netProfit'])
              : '-');
    // Backend-provided estimate; falls back to netProfit when the key is absent.
    final estimatedNetProfit =
        _toDouble(summary['estimatedNetProfit']) ?? netProfit;
    final resultCards = [
      _SummaryCard(
        title: 'Net Kar / Zarar',
        value: netProfitValue,
        icon: Icons.account_balance_wallet,
        valueColor: netProfit != null && netProfit < 0
            ? AppDesignTokens.destructive
            : AppDesignTokens.textPrimary,
      ),
      _SummaryCard(
        title:
            loc?.translate('estimatedNetProfitLoss') ??
            'Tahmini Net Kâr / Zarar',
        value: estimatedNetProfit != null
            ? formatCurrency(estimatedNetProfit)
            : '-',
        icon: Icons.account_balance_wallet,
        valueColor: estimatedNetProfit != null && estimatedNetProfit < 0
            ? AppDesignTokens.destructive
            : AppDesignTokens.textPrimary,
      ),
    ];

    final operationCards = [
      _SummaryCard(
        title: 'Toplam İndirim',
        value: summary['totalDiscountAmount'] != null
            ? formatCurrency(summary['totalDiscountAmount'])
            : '-',
        icon: Icons.percent,
      ),
      _SummaryCard(
        title: 'Doluluk Oranı',
        value: summary['occupancyRate'] != null
            ? '%${(summary['occupancyRate'] is num ? (summary['occupancyRate'] as num).toStringAsFixed(2) : summary['occupancyRate'].toString())}'
            : '-',
        icon: Icons.event_seat,
      ),
    ];

    final crossAxisCount = isMobile ? 2 : 4;
    final aspectRatio = isMobile ? 0.95 : 1.8;

    Widget buildSection(String sectionTitle, List<_SummaryCard> cards) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(sectionTitle, style: AppTypography.bodyStrong),
          const SizedBox(height: 8),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossAxisCount,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              childAspectRatio: aspectRatio,
            ),
            itemCount: cards.length,
            itemBuilder: (context, i) => cards[i],
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        buildSection('GENEL', generalCards),
        const SizedBox(height: 12),
        buildSection('GELİRLER', incomeCards),
        const SizedBox(height: 12),
        buildSection('ÖDEMELER', paymentCards),
        const SizedBox(height: 12),
        buildSection('GİDERLER', expenseCards),
        const SizedBox(height: 12),
        buildSection('SONUÇ', resultCards),
        const SizedBox(height: 12),
        buildSection('OPERASYON', operationCards),
      ],
    );
  }

  double? _toDouble(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString());
  }

  Widget _buildMemberTypeBreakdown(
    Map<String, dynamic> data,
    AppLocalizations? loc,
  ) {
    final list = (data['memberTypeBreakdown'] as List?) ?? [];
    if (list.isEmpty) return const SizedBox();
    return Card(
      color: AppDesignTokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: AppDesignTokens.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Üye Tipi Dağılımı', style: AppTypography.cardTitle),
            const SizedBox(height: 8),
            ...list.map(
              (e) => Row(
                children: [
                  Container(
                    width: 16,
                    height: 16,
                    margin: const EdgeInsets.only(right: 8),
                    decoration: BoxDecoration(
                      color: _parseColor(e['memberTypeColor']),
                      shape: BoxShape.circle,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      e['memberTypeName'] ?? '-',
                      style: AppTypography.body,
                    ),
                  ),
                  Text(
                    e['memberCount']?.toString() ?? '-',
                    style: AppTypography.bodyStrong,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInstructorSessionSection(Map<String, dynamic> data) {
    final list = (data['instructorSessionBreakdown'] as List?) ?? [];
    if (list.isEmpty) return const SizedBox.shrink();

    String salonLabel(Map row) {
      final salonName = row['salonName']?.toString().trim();
      if (salonName != null && salonName.isNotEmpty) return salonName;
      final salonId = row['salonId'];
      if (salonId != null) return 'Salon ID $salonId';
      return '-';
    }

    int safeInt(dynamic value) {
      if (value is int) return value;
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '') ?? 0;
    }

    double safeDouble(dynamic value) {
      if (value is int) return value.toDouble();
      if (value is double) return value;
      if (value is num) return value.toDouble();
      return double.tryParse(value?.toString() ?? '') ?? 0;
    }

    return Card(
      color: AppDesignTokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: AppDesignTokens.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Eğitmen Seans Raporu', style: AppTypography.cardTitle),
            const SizedBox(height: 8),
            ...list.map((e) {
              final row = e is Map
                  ? Map<String, dynamic>.from(e)
                  : <String, dynamic>{};
              final instructorName = row['instructorName']?.toString().trim();
              final sessionCount = safeInt(row['sessionCount']);
              final participantCount = safeInt(row['participantCount']);
              final groupSessionCount = safeInt(row['groupSessionCount']);
              final individualSessionCount = safeInt(
                row['individualSessionCount'],
              );
              final groupSessionFee = safeDouble(row['groupSessionFee']);
              final individualSessionFee = safeDouble(
                row['individualSessionFee'],
              );
              final groupPayment = groupSessionCount * groupSessionFee;
              final individualPayment =
                  individualSessionCount * individualSessionFee;
              final totalInstructorPayout = safeDouble(
                row['totalInstructorPayout'],
              );

              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => InstructorSessionDetailPage(data: row),
                      ),
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 8,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Eğitmen: ${instructorName != null && instructorName.isNotEmpty ? instructorName : '-'}',
                          style: AppTypography.bodyStrong,
                        ),
                        Text(
                          'Salon: ${salonLabel(row)}',
                          style: AppTypography.caption,
                        ),
                        Text(
                          'Toplam Seans Sayısı: $sessionCount',
                          style: AppTypography.caption,
                        ),
                        Text(
                          'Katılımcı Sayısı: $participantCount',
                          style: AppTypography.caption,
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            const Expanded(
                              flex: 3,
                              child: Text('Grup:', style: AppTypography.label),
                            ),
                            Expanded(
                              flex: 3,
                              child: Text(
                                '$groupSessionCount seans',
                                style: AppTypography.caption,
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                formatCurrency(groupPayment),
                                textAlign: TextAlign.right,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.caption,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            const Expanded(
                              flex: 3,
                              child: Text(
                                'Bireysel:',
                                style: AppTypography.label,
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Text(
                                '$individualSessionCount seans',
                                style: AppTypography.caption,
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                formatCurrency(individualPayment),
                                textAlign: TextAlign.right,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.caption,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            const Expanded(
                              flex: 6,
                              child: Text(
                                'Toplam:',
                                style: AppTypography.label,
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                formatCurrency(totalInstructorPayout),
                                textAlign: TextAlign.right,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.bodyStrong,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        const Divider(height: 1),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  Future<void> _onCardActionSelected(String value) async {
    if (value == _cardActionAdd) {
      await _openManualCardUsageDialog();
      return;
    }
    if (value == _cardActionHistory) {
      await _openManualCardUsageHistory();
    }
  }

  Future<void> _openManualCardUsageDialog() async {
    final created = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return const ManualCardUsageDialog();
      },
    );

    if (created == true) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            actionSuccessMessage(context, ActionFeedback.manualCardUsageCreate),
          ),
          backgroundColor: AppDesignTokens.success,
        ),
      );
    }
  }

  Future<void> _openManualCardUsageHistory() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const ManualCardUsageHistoryPage()),
    );
  }

  // Kartlı Üyelik Geliri Section
  Widget _buildCardBasedMembershipSection(Map<String, dynamic> data) {
    final cardBasedRevenueByType =
        (data['cardBasedRevenueByType'] as List?) ?? [];
    print('[Reports] cardBasedRevenueByType: $cardBasedRevenueByType');

    return Card(
      color: AppDesignTokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: AppDesignTokens.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Expanded(
                  child: Text(
                    'Kartlı Sistem Geliri Dağılımı',
                    style: AppTypography.cardTitle,
                  ),
                ),
                PopupMenuButton<String>(
                  onSelected: _onCardActionSelected,
                  tooltip: 'Kartlı Sistem İşlemleri',
                  itemBuilder: (_) => [
                    PopupMenuItem<String>(
                      value: _cardActionAdd,
                      child: Row(
                        children: [
                          Icon(AppIcons.create, size: 18),
                          SizedBox(width: 8),
                          Text('Manuel Kullanım Ekle'),
                        ],
                      ),
                    ),
                    PopupMenuItem<String>(
                      value: _cardActionHistory,
                      child: Row(
                        children: [
                          Icon(AppIcons.history, size: 18),
                          SizedBox(width: 8),
                          Text('Manuel Kullanım Geçmişi'),
                        ],
                      ),
                    ),
                  ],
                  icon: const Icon(
                    Icons.more_vert,
                    color: AppDesignTokens.textPrimary,
                  ),
                  iconSize: 18,
                  splashRadius: 18,
                  padding: EdgeInsets.zero,
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (cardBasedRevenueByType.isEmpty)
              const Text('Kartlı sistem geliri yok', style: AppTypography.body)
            else
              ...cardBasedRevenueByType.map((e) {
                final row = e is Map ? e : <String, dynamic>{};
                final typeName = row['name'] ?? '-';
                final count = row['count'] ?? 0;
                final revenue = row['revenue'];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          typeName.toString(),
                          style: AppTypography.body,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${count.toString()} kullanım',
                        style: AppTypography.caption,
                      ),
                      const SizedBox(width: 16),
                      Text(
                        revenue != null ? formatCurrency(revenue) : '-',
                        style: AppTypography.bodyStrong,
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _buildOccupancyBreakdown(
    Map<String, dynamic> data,
    AppLocalizations? loc,
  ) {
    final list = (data['occupancyBreakdown'] as List?) ?? [];
    if (list.isEmpty) return const SizedBox();

    List filteredList = list;
    if (_rangeType == 'weekly' && _dateRange != null) {
      // Keep only rows inside the selected range; the range end may be earlier
      // than the end of the calendar week (e.g. "This Week" ends today).
      final weekStart = _dateRange!.start.subtract(
        Duration(days: _dateRange!.start.weekday - 1),
      );
      final weekEnd = _dateRange!.end;
      filteredList = list.where((e) {
        final label = e['label']?.toString();
        if (label == null) return false;
        DateTime? date;
        try {
          date = DateTime.parse(label);
        } catch (_) {
          return false;
        }
        return !date.isBefore(weekStart) && !date.isAfter(weekEnd);
      }).toList();
    } else if (_rangeType == 'daily' && _dateRange != null) {
      final day = _dateRange!.start;
      filteredList = list.where((e) {
        final label = e['label']?.toString();
        if (label == null) return false;
        DateTime? date;
        try {
          date = DateTime.parse(label);
        } catch (_) {
          return false;
        }
        return date.year == day.year &&
            date.month == day.month &&
            date.day == day.day;
      }).toList();
    }

    if (filteredList.isEmpty) return const SizedBox();
    return Card(
      color: AppDesignTokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: AppDesignTokens.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Doluluk Oranı', style: AppTypography.cardTitle),
            const SizedBox(height: 8),
            ...filteredList.map(
              (e) => Row(
                children: [
                  Expanded(
                    child: Text(e['label'] ?? '-', style: AppTypography.body),
                  ),
                  Text(
                    '${e['occupiedSlots'] ?? '-'} / ${e['totalSlots'] ?? '-'}',
                    style: AppTypography.caption,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    e['occupancyRate'] != null
                        ? '%${(e['occupancyRate'] is num ? (e['occupancyRate'] as num).toStringAsFixed(2) : e['occupancyRate'].toString())}'
                        : '-',
                    style: AppTypography.bodyStrong,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class InstructorSessionDetailPage extends StatelessWidget {
  final Map<String, dynamic> data;

  const InstructorSessionDetailPage({super.key, required this.data});

  int _safeInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  String _formatTurkishDate(dynamic value) {
    final raw = value?.toString().trim() ?? '';
    if (raw.isEmpty) return '-';
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    final day = parsed.day.toString().padLeft(2, '0');
    final month = parsed.month.toString().padLeft(2, '0');
    final year = parsed.year.toString();
    return '$day.$month.$year';
  }

  String _sessionSalonLabel(Map<String, dynamic> sessionRow) {
    final salonName = sessionRow['salonName']?.toString().trim();
    if (salonName != null && salonName.isNotEmpty) return salonName;
    final salonId = sessionRow['salonId'];
    if (salonId != null) return 'Salon ID $salonId';
    return '-';
  }

  String _memberNames(dynamic membersValue) {
    if (membersValue is! List || membersValue.isEmpty) return 'Üye bilgisi yok';
    final names = membersValue
        .map((e) {
          if (e is! Map) return '';
          return e['memberName']?.toString().trim() ?? '';
        })
        .where((name) => name.isNotEmpty)
        .toList();
    if (names.isEmpty) return 'Üye bilgisi yok';
    return names.join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final instructorName = data['instructorName']?.toString().trim();
    final sessionCount = _safeInt(data['sessionCount']);
    final participantCount = _safeInt(data['participantCount']);
    final sessions = (data['sessions'] as List?) ?? const [];

    return Scaffold(
      backgroundColor: AppDesignTokens.backgroundPrimary,
      appBar: AppBar(
        toolbarHeight: 46,
        backgroundColor: AppDesignTokens.surface,
        foregroundColor: AppDesignTokens.textPrimary,
        iconTheme: const IconThemeData(color: AppDesignTokens.textPrimary),
        title: Text(
          '${instructorName != null && instructorName.isNotEmpty ? instructorName : '-'} - Seans Detayları',
          style: AppTypography.cardTitle,
        ),
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            color: AppDesignTokens.surface,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 2),
                Text(
                  'Toplam Seans Sayısı: $sessionCount',
                  style: AppTypography.body,
                ),
                const SizedBox(height: 6),
                Text(
                  'Katılımcı Sayısı: $participantCount',
                  style: AppTypography.body,
                ),
                const SizedBox(height: 2),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: sessions.isEmpty
                ? const Center(child: Text('Detay bulunamadı'))
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    itemCount: sessions.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final rawSession = sessions[index];
                      final sessionRow = rawSession is Map
                          ? Map<String, dynamic>.from(rawSession)
                          : <String, dynamic>{};
                      final formattedDate = _formatTurkishDate(
                        sessionRow['date'],
                      );
                      final time = sessionRow['time']?.toString().trim();
                      final salon = _sessionSalonLabel(sessionRow);
                      final members =
                          (sessionRow['members'] as List?) ?? const [];
                      final sessionParticipantCount =
                          sessionRow['participantCount'] == null
                          ? (members.isNotEmpty ? members.length : 0)
                          : _safeInt(sessionRow['participantCount']);
                      final memberNames = _memberNames(sessionRow['members']);

                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '$formattedDate  ${time != null && time.isNotEmpty ? time : '-'}',
                              style: AppTypography.caption.copyWith(
                                fontWeight: FontWeight.w600,
                                color: AppDesignTokens.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '$salon · $sessionParticipantCount katılımcı',
                              style: AppTypography.caption.copyWith(
                                color: AppDesignTokens.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              memberNames,
                              softWrap: true,
                              style: AppTypography.caption.copyWith(
                                color: AppDesignTokens.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final String title;
  final String value;
  final IconData icon;
  final Color valueColor;
  const _SummaryCard({
    required this.title,
    required this.value,
    required this.icon,
    this.valueColor = AppDesignTokens.textPrimary,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 120),
      child: Card(
        color: AppDesignTokens.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: const BorderSide(color: AppDesignTokens.border),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(icon, color: AppDesignTokens.textPrimary, size: 28),
              const SizedBox(height: 8),
              Flexible(
                child: Center(
                  child: Text(
                    value,
                    style: AppTypography.numericKpi.copyWith(
                      fontSize: 22,
                      color: valueColor,
                    ),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Center(
                child: Text(
                  title,
                  style: AppTypography.label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
