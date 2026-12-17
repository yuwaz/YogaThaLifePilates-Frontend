/// Typed view of `GET /settings/studio/setup-progress`.
///
/// Requirement keys mirror the backend (`salons`, `equipment`,
/// `memberTypes`, `paymentMethods`, `lessonPackages`, `teachingUsers`).
class StudioSetupProgress {
  final int studioId;
  final Map<String, bool> requirements;
  final int completedCount;
  final int totalCount;
  final int progressPercent;
  final bool reservationSetupReady;
  final bool setupCompleted;
  final bool legacyOnboardingCompleted;

  const StudioSetupProgress({
    required this.studioId,
    required this.requirements,
    required this.completedCount,
    required this.totalCount,
    required this.progressPercent,
    required this.reservationSetupReady,
    required this.setupCompleted,
    required this.legacyOnboardingCompleted,
  });

  static const List<String> knownRequirementKeys = [
    'salons',
    'equipment',
    'memberTypes',
    'paymentMethods',
    'lessonPackages',
    'teachingUsers',
  ];

  bool isSatisfied(String key) => requirements[key] ?? false;

  /// Requirement keys still missing, in backend order.
  List<String> get missingRequirements => [
    for (final key in requirements.keys)
      if (requirements[key] != true) key,
  ];

  /// First unmet requirement by setup priority (salons → equipment →
  /// member types → payment methods → lesson packages → teaching users),
  /// falling back to any unknown key the backend may add. Null when done.
  String? get nextMissingRequirement {
    for (final key in knownRequirementKeys) {
      if (requirements.containsKey(key) && requirements[key] != true) {
        return key;
      }
    }
    for (final key in requirements.keys) {
      if (!knownRequirementKeys.contains(key) && requirements[key] != true) {
        return key;
      }
    }
    return null;
  }

  /// Returns null for anything that is not a well-formed progress payload
  /// (fail closed: callers must never treat junk as "setup complete").
  static StudioSetupProgress? tryFromJson(dynamic json) {
    if (json is! Map) return null;
    final map = json.map((k, v) => MapEntry(k.toString(), v));

    final studioId = _readInt(map['studioId']);
    if (studioId == null || studioId <= 0) return null;

    final rawRequirements = map['requirements'];
    if (rawRequirements is! Map) return null;
    final requirements = <String, bool>{};
    for (final entry in rawRequirements.entries) {
      final value = entry.value;
      if (value is! bool) return null;
      requirements[entry.key.toString()] = value;
    }

    final derivedCompleted = requirements.values.where((v) => v).length;
    final completedCount = _readInt(map['completedCount']) ?? derivedCompleted;
    final totalCount = _readInt(map['totalCount']) ?? requirements.length;
    if (totalCount < 0 || completedCount < 0 || completedCount > totalCount) {
      return null;
    }
    final progressPercent =
        _readInt(map['progressPercent']) ??
        (totalCount == 0 ? 0 : (completedCount * 100 / totalCount).round());

    return StudioSetupProgress(
      studioId: studioId,
      requirements: Map.unmodifiable(requirements),
      completedCount: completedCount,
      totalCount: totalCount,
      progressPercent: progressPercent.clamp(0, 100),
      reservationSetupReady: map['reservationSetupReady'] == true,
      // Only an explicit true counts; a missing flag is "not complete".
      setupCompleted: map['setupCompleted'] == true,
      legacyOnboardingCompleted: map['legacyOnboardingCompleted'] == true,
    );
  }

  static int? _readInt(dynamic value) {
    if (value is int) return value;
    if (value is num && value.isFinite) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }
}
