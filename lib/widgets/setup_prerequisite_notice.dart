import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../pages/main_page.dart';
import '../providers/auth_provider.dart';
import '../providers/guided_tour_provider.dart';
import '../theme/app_design_tokens.dart';

/// Explains a missing setup prerequisite where an action would otherwise
/// dead-end (no salon to book into, no member type to pick, ...) and offers
/// the contextual guided tour for exactly that requirement. Users who cannot
/// create setup records only get the explanation.
class SetupPrerequisiteNotice extends ConsumerWidget {
  /// Setup requirement key: `salons`, `equipment`, `memberTypes`,
  /// `paymentMethods` or `lessonPackages`.
  final String requirement;

  /// Dense variant for use inside forms.
  final bool compact;

  const SetupPrerequisiteNotice({
    super.key,
    required this.requirement,
    this.compact = false,
  });

  static String titleFor(AppLocalizations? loc, String requirement) =>
      _text(loc, requirement, 'Title', _fallbackTitles);

  static String bodyFor(AppLocalizations? loc, String requirement) =>
      _text(loc, requirement, 'Body', _fallbackBodies);

  static const _fallbackTitles = {
    'salons': 'A salon is required first',
    'equipment': 'This salon has no equipment yet',
    'memberTypes': 'A member type is required first',
    'paymentMethods': 'A payment method is required first',
    'lessonPackages': 'A lesson package is required first',
  };
  static const _fallbackBodies = {
    'salons':
        'Reservations are booked into a salon. Create your first salon in Settings to start scheduling.',
    'equipment':
        'Each reservation takes one piece of equipment (a mat or a reformer). Add equipment to this salon in Settings.',
    'memberTypes':
        'Every member belongs to a member type used for pricing and reports. Create one in Settings, then add the member.',
    'paymentMethods':
        'Payments are recorded with a method such as cash or card. Add one in Settings, then record the payment.',
    'lessonPackages':
        'Packages define lesson counts and prices you assign to members. Create one in Settings, then assign it.',
  };

  static String _text(
    AppLocalizations? loc,
    String requirement,
    String suffix,
    Map<String, String> fallbacks,
  ) {
    final key =
        'prereq${requirement[0].toUpperCase()}${requirement.substring(1)}$suffix';
    final translated = loc?.translate(key);
    if (translated != null && translated != key) return translated;
    return fallbacks[requirement] ?? requirement;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final loc = AppLocalizations.of(context);
    final canSetUp = canManageSetupResources(ref.watch(authProvider));
    return Container(
      key: ValueKey('setupPrerequisite-$requirement'),
      padding: EdgeInsets.all(compact ? 12 : 16),
      decoration: BoxDecoration(
        color: AppDesignTokens.backgroundSecondary,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppDesignTokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.info_outline,
                size: 20,
                color: AppDesignTokens.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  titleFor(loc, requirement),
                  style: compact
                      ? AppTypography.bodyStrong
                      : AppTypography.cardTitle,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(bodyFor(loc, requirement), style: AppTypography.body),
          const SizedBox(height: 10),
          if (canSetUp)
            Align(
              alignment: Alignment.centerRight,
              child: ElevatedButton.icon(
                key: ValueKey('setupPrerequisiteAction-$requirement'),
                style: AppButtonStyles.primary,
                onPressed: () =>
                    launchContextualSetup(context, ref, requirement),
                icon: const Icon(Icons.arrow_forward, size: 16),
                label: Text(loc?.translate('setupNow') ?? 'Set up now'),
              ),
            )
          else
            Text(
              loc?.translate('askAdminForSetup') ??
                  'Ask your studio administrator to complete this setup first.',
              style: AppTypography.caption,
            ),
        ],
      ),
    );
  }
}

/// Starts contextual guidance for [requirement]: closes any open dialogs or
/// pushed pages back to the main shell (where the tour overlay lives) and
/// begins the walkthrough at that requirement only. The shell is identified
/// by its route, never by `isFirst`: after login the first route is the
/// entry page and popping to it would leave the authenticated shell.
void launchContextualSetup(
  BuildContext context,
  WidgetRef ref,
  String requirement,
) {
  ref
      .read(guidedTourControllerProvider.notifier)
      .startContextualSetup(requirement);
  Navigator.of(context, rootNavigator: true).popUntil(MainPage.isHostRoute);
}

/// Modal variant for action handlers that would otherwise open a form that
/// cannot be completed.
Future<void> showSetupPrerequisiteDialog(
  BuildContext context,
  String requirement,
) {
  final loc = AppLocalizations.of(context);
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppDesignTokens.surface,
      contentPadding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
      content: SingleChildScrollView(
        child: SetupPrerequisiteNotice(requirement: requirement),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(loc?.translate('close') ?? 'Close'),
        ),
      ],
    ),
  );
}
